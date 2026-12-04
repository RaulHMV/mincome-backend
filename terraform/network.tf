# Red privada: solo subredes privadas en dos zonas, sin internet gateway ni
# NAT. Lo que corre aquí (backend Lambda, RDS Proxy, RDS) no sale a internet.
# La Lambda del backend llega a:
#   - RDS Proxy, por security groups encadenados (database.tf).
#   - La Lambda de IA, que corre fuera de la VPC, por un VPC endpoint de
#     interfaz de Lambda (abajo). Evita un NAT (~32 USD/mes).

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "mincome"
  }
}

resource "aws_subnet" "private" {
  count = length(local.azs)

  vpc_id                  = aws_vpc.main.id
  availability_zone       = local.azs[count.index]
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, count.index)
  map_public_ip_on_launch = false

  tags = {
    Name = "mincome-private-${local.azs[count.index]}"
    Tier = "private"
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "mincome-private"
  }
}

resource "aws_route_table_association" "private" {
  count = length(aws_subnet.private)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# Sin reglas: el security group por omisión no deja pasar nada.
resource "aws_default_security_group" "main" {
  vpc_id = aws_vpc.main.id
}

resource "aws_security_group" "backend_lambda" {
  name        = "mincome-backend-lambda"
  description = "Mincome backend Lambda: only reaches the RDS Proxy and the Lambda API endpoint."
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "mincome-backend-lambda"
  }
}

resource "aws_security_group" "lambda_endpoint" {
  name        = "mincome-lambda-endpoint"
  description = "Interface VPC endpoint for the Lambda API (backend invokes the AI wrapper)."
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "mincome-lambda-endpoint"
  }
}

resource "aws_vpc_security_group_egress_rule" "backend_lambda_to_lambda_endpoint" {
  security_group_id            = aws_security_group.backend_lambda.id
  description                  = "HTTPS to the Lambda API endpoint"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.lambda_endpoint.id
}

resource "aws_vpc_security_group_ingress_rule" "lambda_endpoint_from_backend" {
  security_group_id            = aws_security_group.lambda_endpoint.id
  description                  = "HTTPS from the backend Lambda"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.backend_lambda.id
}

data "aws_iam_policy_document" "lambda_endpoint" {
  # Desde la VPC solo se puede invocar la Lambda de IA.
  statement {
    actions   = ["lambda:InvokeFunction"]
    resources = ["${local.ai_wrapper_function_arn}*"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
  }
}

resource "aws_vpc_endpoint" "lambda" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.lambda"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.lambda_endpoint.id]
  policy              = data.aws_iam_policy_document.lambda_endpoint.json

  tags = {
    Name = "mincome-lambda"
  }
}
