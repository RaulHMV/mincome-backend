<#
.SYNOPSIS
  Abre un túnel local hacia la base de datos RDS privada (para DBeaver, psql, etc.).

.DESCRIPTION
  laptop --SSH--> EC2 Instance Connect Endpoint --> bastión --> RDS:5432
  (infra en terraform/db-access.tf). Usa una llave SSH temporal que se envía con
  IAM (válida 60 s; la sesión sigue abierta). Muestra las credenciales del
  usuario maestro (Secrets Manager) y deja el túnel abierto hasta Ctrl+C.

  Requisitos: AWS CLI v2 con credenciales de la cuenta de Mincome y OpenSSH
  (ssh/ssh-keygen; vienen con Windows 10/11).

.EXAMPLE
  $env:AWS_PROFILE = "mincome"
  .\scripts\db-tunnel.ps1                # localhost:5432
  .\scripts\db-tunnel.ps1 -LocalPort 5433
#>
param(
  [int]$LocalPort = 5432,
  [string]$Region = $(if ($env:AWS_REGION) { $env:AWS_REGION } else { "us-east-2" }),
  [string]$DbInstanceIdentifier = "mincome-postgresql",
  [string]$BastionName = "mincome-database-bastion",
  [switch]$NoCredentials
)

$ErrorActionPreference = "Stop"

$db = aws rds describe-db-instances --region $Region --db-instance-identifier $DbInstanceIdentifier `
  --query "DBInstances[0].{host:Endpoint.Address,port:Endpoint.Port,db:DBName,user:MasterUsername,secret:MasterUserSecret.SecretArn}" `
  --output json | ConvertFrom-Json
if (-not $db) { throw "No se encontró la instancia RDS '$DbInstanceIdentifier'." }

$bastion = aws ec2 describe-instances --region $Region `
  --filters "Name=tag:Name,Values=$BastionName" "Name=instance-state-name,Values=pending,running,stopped" `
  --query "Reservations[0].Instances[0].{id:InstanceId,az:Placement.AvailabilityZone,state:State.Name}" `
  --output json | ConvertFrom-Json
if (-not $bastion -or -not $bastion.id) {
  throw "No existe el bastión '$BastionName'. Aplica terraform con enable_database_access_endpoint = true."
}
if ($bastion.state -eq "stopped") {
  Write-Host "Encendiendo el bastión $($bastion.id)..."
  aws ec2 start-instances --region $Region --instance-ids $bastion.id | Out-Null
}
aws ec2 wait instance-running --region $Region --instance-ids $bastion.id

$keyDir = Join-Path ([System.IO.Path]::GetTempPath()) "mincome-db-tunnel-$PID"
New-Item -ItemType Directory -Force $keyDir | Out-Null
$key = Join-Path $keyDir "id_ed25519"

try {
  # Cadena cruda: -N "" (sin passphrase) igual en PowerShell 5.1 y 7.
  Start-Process ssh-keygen -ArgumentList "-q -t ed25519 -N `"`" -f `"$key`"" -NoNewWindow -Wait
  if (-not (Test-Path "$key.pub")) { throw "ssh-keygen no generó la llave temporal." }

  Write-Host ""
  Write-Host "Conexión (DBeaver -> PostgreSQL):" -ForegroundColor Cyan
  Write-Host "  Host:          localhost"
  Write-Host "  Puerto:        $LocalPort"
  Write-Host "  Base de datos: $($db.db)"
  Write-Host "  Usuario:       $($db.user)"
  if (-not $NoCredentials) {
    $secret = aws secretsmanager get-secret-value --region $Region --secret-id $db.secret `
      --query SecretString --output text | ConvertFrom-Json
    Write-Host "  Contraseña:    $($secret.password)"
  }
  Write-Host "  SSL:           require (pestaña SSL -> SSL mode: require)"
  Write-Host ""

  aws ec2-instance-connect send-ssh-public-key --region $Region --instance-id $bastion.id `
    --instance-os-user ec2-user --ssh-public-key "file://$key.pub" | Out-Null

  Write-Host "Túnel localhost:$LocalPort -> $($db.host):$($db.port) vía $($bastion.id) (Ctrl+C para cerrar)..." -ForegroundColor Yellow
  ssh -N -i $key `
    -o "ProxyCommand=aws ec2-instance-connect open-tunnel --region $Region --instance-id $($bastion.id)" `
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL -o LogLevel=ERROR `
    -o ServerAliveInterval=30 -o ExitOnForwardFailure=yes `
    -L "${LocalPort}:$($db.host):$($db.port)" "ec2-user@$($bastion.id)"
}
finally {
  Remove-Item -Recurse -Force $keyDir -ErrorAction SilentlyContinue
}
