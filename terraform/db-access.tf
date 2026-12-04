# Acceso de desarrolladores a PostgreSQL (DBeaver, psql) sin exponer la base a
# internet. EC2 Instance Connect Endpoint (EICE) solo permite los puertos 22 y
# 3389, así que llegamos por SSH a un bastión mínimo (t4g.nano, sin IP pública
# ni llave fija) y desde ahí hacemos port-forwarding a RDS:
#
#   laptop --SSH (IAM, ec2-instance-connect)--> EICE --> bastión --5432--> RDS
#
# Ver docs/base-de-datos.md y scripts/db-tunnel.ps1. Solo llega a la instancia
# RDS (no al proxy, que exige IAM auth).

data "aws_ssm_parameter" "bastion_ami" {
  count = var.enable_database_access_endpoint ? 1 : 0

  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

resource "aws_security_group" "database_access_endpoint" {
  count = var.enable_database_access_endpoint ? 1 : 0

  name        = "mincome-database-access-endpoint"
  description = "EC2 Instance Connect Endpoint for developer access to PostgreSQL."
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "mincome-database-access-endpoint"
  }
}

resource "aws_security_group" "database_bastion" {
  count = var.enable_database_access_endpoint ? 1 : 0

  name        = "mincome-database-bastion"
  description = "SSH bastion used to port-forward to PostgreSQL."
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "mincome-database-bastion"
  }
}

resource "aws_vpc_security_group_egress_rule" "access_endpoint_to_bastion" {
  count = var.enable_database_access_endpoint ? 1 : 0

  security_group_id            = aws_security_group.database_access_endpoint[0].id
  description                  = "SSH to the database bastion"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.database_bastion[0].id
}

resource "aws_vpc_security_group_ingress_rule" "bastion_from_access_endpoint" {
  count = var.enable_database_access_endpoint ? 1 : 0

  security_group_id            = aws_security_group.database_bastion[0].id
  description                  = "SSH from the EC2 Instance Connect Endpoint"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.database_access_endpoint[0].id
}

resource "aws_vpc_security_group_egress_rule" "bastion_to_database" {
  count = var.enable_database_access_endpoint ? 1 : 0

  security_group_id            = aws_security_group.database_bastion[0].id
  description                  = "PostgreSQL to the RDS instance"
  ip_protocol                  = "tcp"
  from_port                    = var.database_port
  to_port                      = var.database_port
  referenced_security_group_id = aws_security_group.database.id
}

resource "aws_vpc_security_group_ingress_rule" "database_from_bastion" {
  count = var.enable_database_access_endpoint ? 1 : 0

  security_group_id            = aws_security_group.database.id
  description                  = "PostgreSQL from the database bastion"
  ip_protocol                  = "tcp"
  from_port                    = var.database_port
  to_port                      = var.database_port
  referenced_security_group_id = aws_security_group.database_bastion[0].id
}

resource "aws_ec2_instance_connect_endpoint" "database_access" {
  count = var.enable_database_access_endpoint ? 1 : 0

  subnet_id          = aws_subnet.private[0].id
  security_group_ids = [aws_security_group.database_access_endpoint[0].id]
  preserve_client_ip = false

  tags = {
    Name = "mincome-database-access"
  }
}

resource "aws_instance" "database_bastion" {
  count = var.enable_database_access_endpoint ? 1 : 0

  ami                         = data.aws_ssm_parameter.bastion_ami[0].value
  instance_type               = "t4g.nano"
  subnet_id                   = aws_subnet.private[0].id
  vpc_security_group_ids      = [aws_security_group.database_bastion[0].id]
  associate_public_ip_address = false

  # Amazon Linux 2023 ya trae ec2-instance-connect: las llaves SSH se envían
  # temporalmente con IAM (ec2-instance-connect:SendSSHPublicKey).
  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_size = 8
    volume_type = "gp3"
    encrypted   = true
  }

  lifecycle {
    ignore_changes = [ami]
  }

  tags = {
    Name = "mincome-database-bastion"
  }
}
