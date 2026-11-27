# Backend Lambda -> RDS Proxy -> RDS PostgreSQL.
#
# - RDS genera la contraseña maestra y la guarda (y rota) en Secrets Manager
#   (manage_master_user_password): no pasa por variables ni por el estado de
#   Terraform, y nadie necesita conectarse a la base para aplicar esto. Así el
#   stack se aplica completo desde GitHub Actions, sin red hacia la base.
# - El proxy entra a la base con ese secreto. La Lambda entra al proxy con un
#   token IAM (rds-db:connect, IAM auth REQUIRED), sin contraseña.
# - La base `mincome` la crea RDS (db_name). Las tablas y extensiones las crean
#   las migraciones de TypeORM con `{"job": "migrate"}` en el deploy.
# - Security groups encadenados: solo la Lambda llega al proxy y solo el proxy
#   a la base.
#
# Compromiso: el backend se conecta como el usuario maestro (rds_superuser), no
# como un usuario con menos privilegios. Para separarlos hace falta crear el
# rol dentro de PostgreSQL desde la red de la VPC (p. ej. una migración o una
# Lambda de un solo uso) y apuntar el proxy a su secreto.

resource "aws_security_group" "database" {
  name        = "mincome-database"
  description = "Private PostgreSQL access for Mincome (only from the RDS Proxy)."
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "mincome-database"
  }
}

resource "aws_security_group" "database_proxy" {
  name        = "mincome-database-proxy"
  description = "RDS Proxy between the Mincome backend Lambda and PostgreSQL."
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "mincome-database-proxy"
  }
}

resource "aws_vpc_security_group_egress_rule" "backend_lambda_to_proxy" {
  security_group_id            = aws_security_group.backend_lambda.id
  description                  = "PostgreSQL to the RDS Proxy"
  ip_protocol                  = "tcp"
  from_port                    = var.database_port
  to_port                      = var.database_port
  referenced_security_group_id = aws_security_group.database_proxy.id
}

resource "aws_vpc_security_group_ingress_rule" "proxy_from_backend_lambda" {
  security_group_id            = aws_security_group.database_proxy.id
  description                  = "PostgreSQL from the backend Lambda"
  ip_protocol                  = "tcp"
  from_port                    = var.database_port
  to_port                      = var.database_port
  referenced_security_group_id = aws_security_group.backend_lambda.id
}

resource "aws_vpc_security_group_egress_rule" "proxy_to_database" {
  security_group_id            = aws_security_group.database_proxy.id
  description                  = "PostgreSQL to the RDS instance"
  ip_protocol                  = "tcp"
  from_port                    = var.database_port
  to_port                      = var.database_port
  referenced_security_group_id = aws_security_group.database.id
}

resource "aws_vpc_security_group_ingress_rule" "database_from_proxy" {
  security_group_id            = aws_security_group.database.id
  description                  = "PostgreSQL from the RDS Proxy"
  ip_protocol                  = "tcp"
  from_port                    = var.database_port
  to_port                      = var.database_port
  referenced_security_group_id = aws_security_group.database_proxy.id
}

resource "aws_db_subnet_group" "database" {
  name       = "mincome-database"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_cloudwatch_log_group" "database" {
  for_each = toset(["postgresql", "upgrade"])

  name              = "/aws/rds/instance/mincome-postgresql/${each.value}"
  retention_in_days = var.log_retention_days
}

resource "aws_db_instance" "database" {
  identifier            = "mincome-postgresql"
  engine                = "postgres"
  engine_version        = var.database_engine_version
  instance_class        = var.database_instance_class
  allocated_storage     = var.database_storage_gb
  max_allocated_storage = var.database_storage_gb * 2
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name                     = var.database_name
  username                    = var.database_master_username
  manage_master_user_password = true
  port                        = var.database_port

  db_subnet_group_name   = aws_db_subnet_group.database.name
  vpc_security_group_ids = [aws_security_group.database.id]
  publicly_accessible    = false
  multi_az               = var.database_multi_az

  backup_retention_period    = 7
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true
  # Los logs van a grupos con retención (arriba), no a unos que crecen sin fin.
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  deletion_protection       = var.database_deletion_protection
  skip_final_snapshot       = var.database_skip_final_snapshot
  final_snapshot_identifier = var.database_skip_final_snapshot ? null : "mincome-postgresql-final"

  tags = {
    Name = "mincome-postgresql"
  }

  depends_on = [aws_cloudwatch_log_group.database]
}

locals {
  database_master_secret_arn = aws_db_instance.database.master_user_secret[0].secret_arn
}

data "aws_iam_policy_document" "database_proxy_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "database_proxy" {
  name               = "mincome-database-proxy"
  assume_role_policy = data.aws_iam_policy_document.database_proxy_assume.json
}

data "aws_iam_policy_document" "database_proxy_secret" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.database_master_secret_arn]
  }

  # El secreto que maneja RDS se cifra con la llave aws/secretsmanager.
  statement {
    actions   = ["kms:Decrypt"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "database_proxy_secret" {
  name   = "read-database-secret"
  role   = aws_iam_role.database_proxy.id
  policy = data.aws_iam_policy_document.database_proxy_secret.json
}

resource "aws_db_proxy" "database" {
  name                   = "mincome-database"
  engine_family          = "POSTGRESQL"
  role_arn               = aws_iam_role.database_proxy.arn
  vpc_subnet_ids         = aws_subnet.private[*].id
  vpc_security_group_ids = [aws_security_group.database_proxy.id]
  require_tls            = true
  idle_client_timeout    = 1800
  debug_logging          = false

  auth {
    description               = "Mincome backend"
    auth_scheme               = "SECRETS"
    iam_auth                  = "REQUIRED"
    client_password_auth_type = "POSTGRES_SCRAM_SHA_256"
    secret_arn                = local.database_master_secret_arn
  }

  tags = {
    Name = "mincome-database"
  }

  depends_on = [aws_iam_role_policy.database_proxy_secret]
}

resource "aws_db_proxy_default_target_group" "database" {
  db_proxy_name = aws_db_proxy.database.name

  connection_pool_config {
    max_connections_percent      = 90
    max_idle_connections_percent = 50
    connection_borrow_timeout    = 120
  }
}

resource "aws_db_proxy_target" "database" {
  db_proxy_name          = aws_db_proxy.database.name
  target_group_name      = aws_db_proxy_default_target_group.database.name
  db_instance_identifier = aws_db_instance.database.identifier
}
