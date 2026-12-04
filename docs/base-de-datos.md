# Conectarse a la base de datos de producción (DBeaver / psql)

La base (RDS PostgreSQL `mincome-postgresql`, us-east-2) es **privada**: no tiene
IP pública. Para entrar desde tu computadora se abre un túnel SSH autenticado con
IAM:

```
tu laptop :5432 --SSH--> EC2 Instance Connect Endpoint --> bastión t4g.nano --> RDS :5432
```

La infraestructura está en [`terraform/db-access.tf`](../terraform/db-access.tf)
(`enable_database_access_endpoint = true`, activado por defecto). El bastión no
tiene IP pública ni llave fija; el script manda una llave temporal (60 s) con
`ec2-instance-connect:SendSSHPublicKey`.

## Requisitos

- AWS CLI v2 con credenciales de la cuenta de Mincome (`231086475576`). Tu
  usuario/rol necesita `rds:DescribeDBInstances`, `ec2:DescribeInstances`,
  `ec2-instance-connect:SendSSHPublicKey`, `ec2-instance-connect:OpenTunnel` y
  `secretsmanager:GetSecretValue` sobre el secreto `rds!db-...`.
- OpenSSH (`ssh`, `ssh-keygen`): ya viene en Windows 10/11, macOS y Linux.
- [DBeaver](https://dbeaver.io/download/) (Community basta).

## 1. Abrir el túnel

```powershell
$env:AWS_PROFILE = "mincome"   # o el perfil/credenciales que uses
.\scripts\db-tunnel.ps1        # escucha en localhost:5432
# .\scripts\db-tunnel.ps1 -LocalPort 5433   si ya tienes un Postgres local en 5432
```

El script imprime host, puerto, base, usuario y **contraseña** (la lee del secreto
que RDS administra y rota). Deja esa ventana abierta; `Ctrl+C` cierra el túnel.

## 2. Configurar DBeaver

1. **Database → New Database Connection → PostgreSQL**.
2. Pestaña **Main**:
   | Campo    | Valor                                         |
   | -------- | --------------------------------------------- |
   | Host     | `localhost`                                   |
   | Port     | `5432` (o el `-LocalPort` que usaste)         |
   | Database | `mincome`                                     |
   | Username | `mincome_admin`                               |
   | Password | la que imprimió el script                     |
3. Pestaña **SSL**: marca *Use SSL* y elige **SSL mode: `require`**.
4. **Test Connection** → **Finish**. Las tablas están en `mincome → Schemas → public`.

> No uses la pestaña *SSH* de DBeaver: el túnel ya lo hace el script.
> Si RDS rota la contraseña, vuelve a correr el script para ver la nueva.

## psql

```powershell
$env:PGSSLMODE = "require"
psql -h localhost -p 5432 -U mincome_admin -d mincome
```

## Cuidado

- Es el usuario **maestro** de producción: puede borrar todo. Para consultas usa
  transacciones (`BEGIN; ... ROLLBACK;`) y no cambies el esquema a mano: las
  migraciones las corre el workflow de Deploy.
- El backend **no** usa esta ruta: entra por RDS Proxy con IAM auth.
- Para quitar el acceso (y su costo, ~US$4/mes del bastión), pon
  `enable_database_access_endpoint = false` y corre Infra.
