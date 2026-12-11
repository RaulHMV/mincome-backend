# Se aplica UNA vez, a mano, con credenciales de administrador de la cuenta.
# Crea lo que los workflows de GitHub necesitan para no usar llaves de AWS:
#
# - Bucket S3 cifrado y versionado para el estado de Terraform del stack
#   principal (../), con bloqueo por archivo (use_lockfile).
# - El proveedor OIDC de GitHub Actions.
# - Tres roles que GitHub asume con OIDC, solo desde el ambiente `production`
#   del repositorio indicado:
#     mincome-terraform          -> infra.yml del backend (terraform apply)
#     mincome-backend-deploy     -> deploy.yml del backend (sube el código de la Lambda)
#     mincome-ai-wrapper-deploy  -> deploy.yml de mincome-ai-wrapper (sube el código de la Lambda)
#
# El estado de este directorio es local (terraform.tfstate, ignorado por Git):
# no contiene secretos y se puede reconstruir importando los recursos.

terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Service   = "mincome"
      ManagedBy = "terraform-bootstrap"
    }
  }
}

variable "aws_region" {
  description = "Region for the state bucket and every Mincome stack."
  type        = string
  default     = "us-east-2"
}

variable "backend_repository" {
  description = "Backend repository as its OIDC sub prefix without repo: (owner/name, or owner@id/name@id with immutable subjects). It also hosts the Terraform workflow."
  type        = string
  # Este repo manda sus subjects inmutables (gh api repos/<repo>/actions/oidc/customization/sub).
  default = "RaulHMV@214726996/mincome-backend@1427672160"
}

variable "ai_wrapper_repository" {
  description = "AI wrapper repository as its OIDC sub prefix without repo: (see backend_repository)."
  type        = string
  default     = "RaulHMV@214726996/mincome-ai-wrapper@1436231607"
}

variable "frontend_repository" {
  description = "Web app repository as its OIDC sub prefix without repo: (see backend_repository)."
  type        = string
  default     = "RaulHMV@214726996/mincome-frontend@1427672243"
}

variable "frontend_extra_repositories" {
  description = "More web app repositories (same format) allowed to assume its deploy role, e.g. a fork."
  type        = list(string)
  default     = []
}

variable "backend_extra_repositories" {
  description = "More backend repositories (same format) allowed to assume the Terraform and backend deploy roles, e.g. a fork."
  type        = list(string)
  default     = []
}

variable "ai_wrapper_extra_repositories" {
  description = "More AI wrapper repositories (same format) allowed to assume its deploy role, e.g. a fork."
  type        = list(string)
  default     = []
}

variable "github_environment" {
  description = "GitHub environment the deploy jobs run in. Only jobs in it can assume the roles."
  type        = string
  default     = "production"
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com provider."
  type        = bool
  default     = true
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  oidc_host  = "token.actions.githubusercontent.com"
  oidc_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : (
    "arn:${local.partition}:iam::${local.account_id}:oidc-provider/${local.oidc_host}"
  )
}

# --- Estado de Terraform ------------------------------------------------------

resource "aws_s3_bucket" "state" {
  bucket = "mincome-terraform-state-${local.account_id}"
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "state_tls_only" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_tls_only.json
}

# --- GitHub OIDC ---------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_trust" {
  for_each = {
    terraform  = concat([var.backend_repository], var.backend_extra_repositories)
    backend    = concat([var.backend_repository], var.backend_extra_repositories)
    ai_wrapper = concat([var.ai_wrapper_repository], var.ai_wrapper_extra_repositories)
    frontend   = concat([var.frontend_repository], var.frontend_extra_repositories)
  }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = [for repo in each.value : "repo:${repo}:environment:${var.github_environment}"]
    }
  }
}

# Terraform crea VPC, RDS, Cognito, IAM, etc.: necesita permisos amplios. Solo
# lo asume el ambiente `production` del repo del backend.
resource "aws_iam_role" "terraform" {
  name                 = "mincome-terraform"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["terraform"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "terraform_admin" {
  role       = aws_iam_role.terraform.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AdministratorAccess"
}

# Los deploys ya no usan CloudFormation: suben el código a una Lambda que
# Terraform creó, publican una versión, la prueban y mueven el alias `live`.
# Cada rol solo toca su función.
locals {
  deploy_functions = {
    backend    = "mincome-backend"
    ai_wrapper = "mincome-ai-wrapper"
  }
}

data "aws_iam_policy_document" "lambda_deploy" {
  for_each = local.deploy_functions

  statement {
    sid = "DeployFunctionCode"
    actions = [
      "lambda:GetAlias",
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
      "lambda:InvokeFunction",
      "lambda:PublishVersion",
      "lambda:UpdateAlias",
      "lambda:UpdateFunctionCode",
    ]
    resources = [
      "arn:${local.partition}:lambda:${var.aws_region}:${local.account_id}:function:${each.value}",
      "arn:${local.partition}:lambda:${var.aws_region}:${local.account_id}:function:${each.value}:*",
    ]
  }
}

resource "aws_iam_policy" "lambda_deploy" {
  for_each = local.deploy_functions

  name   = "mincome-${replace(each.key, "_", "-")}-lambda-deploy"
  policy = data.aws_iam_policy_document.lambda_deploy[each.key].json
}

# Los deploys leen de SSM lo que publicó Terraform (scripts/load-ssm-config.sh).
data "aws_iam_policy_document" "ssm_read" {
  statement {
    sid     = "ReadDeployConfig"
    actions = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = [
      "arn:${local.partition}:ssm:${var.aws_region}:${local.account_id}:parameter/mincome/production/*",
    ]
  }
}

resource "aws_iam_policy" "ssm_read" {
  name   = "mincome-deploy-config-read"
  policy = data.aws_iam_policy_document.ssm_read.json
}

resource "aws_iam_role" "backend_deploy" {
  name                 = "mincome-backend-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["backend"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "backend_deploy" {
  role       = aws_iam_role.backend_deploy.name
  policy_arn = aws_iam_policy.lambda_deploy["backend"].arn
}

resource "aws_iam_role_policy_attachment" "backend_deploy_ssm_read" {
  role       = aws_iam_role.backend_deploy.name
  policy_arn = aws_iam_policy.ssm_read.arn
}

resource "aws_iam_role" "ai_wrapper_deploy" {
  name                 = "mincome-ai-wrapper-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["ai_wrapper"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ai_wrapper_deploy" {
  role       = aws_iam_role.ai_wrapper_deploy.name
  policy_arn = aws_iam_policy.lambda_deploy["ai_wrapper"].arn
}

resource "aws_iam_role_policy_attachment" "ai_wrapper_deploy_ssm_read" {
  role       = aws_iam_role.ai_wrapper_deploy.name
  policy_arn = aws_iam_policy.ssm_read.arn
}

# El front se despliega sin CloudFormation ni Lambda: sube archivos a su bucket
# (creado por Terraform, frontend.tf), invalida la caché de CloudFront y firma
# el APK de Android con la llave que Terraform guardó en Secrets Manager.
data "aws_iam_policy_document" "frontend_deploy" {
  statement {
    sid     = "ListBucket"
    actions = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [
      "arn:${local.partition}:s3:::mincome-frontend-${local.account_id}",
    ]
  }

  statement {
    sid     = "SyncObjects"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "arn:${local.partition}:s3:::mincome-frontend-${local.account_id}/*",
    ]
  }

  statement {
    sid       = "InvalidateCache"
    actions   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
    resources = ["arn:${local.partition}:cloudfront::${local.account_id}:distribution/*"]
  }

  # La llave que firma el APK (terraform/frontend.tf).
  statement {
    sid       = "ReadAndroidSigningKey"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:${local.partition}:secretsmanager:${var.aws_region}:${local.account_id}:secret:mincome/frontend/android-signing-*"]
  }
}

resource "aws_iam_policy" "frontend_deploy" {
  name   = "mincome-frontend-deploy"
  policy = data.aws_iam_policy_document.frontend_deploy.json
}

resource "aws_iam_role" "frontend_deploy" {
  name                 = "mincome-frontend-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["frontend"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "frontend_deploy" {
  role       = aws_iam_role.frontend_deploy.name
  policy_arn = aws_iam_policy.frontend_deploy.arn
}

resource "aws_iam_role_policy_attachment" "frontend_deploy_ssm_read" {
  role       = aws_iam_role.frontend_deploy.name
  policy_arn = aws_iam_policy.ssm_read.arn
}

output "aws_account_id" {
  description = "AWS_ACCOUNT_ID in deploy/production.env of both repos."
  value       = local.account_id
}

output "aws_region" {
  value = var.aws_region
}

output "terraform_state_bucket" {
  description = "GitHub variable TF_STATE_BUCKET (backend repo)."
  value       = aws_s3_bucket.state.bucket
}

output "terraform_role_arn" {
  description = "GitHub variable AWS_TERRAFORM_ROLE_ARN (backend repo)."
  value       = aws_iam_role.terraform.arn
}

output "backend_deploy_role_arn" {
  description = "GitHub variable AWS_DEPLOY_ROLE_ARN (backend repo)."
  value       = aws_iam_role.backend_deploy.arn
}

output "ai_wrapper_deploy_role_arn" {
  description = "GitHub variable AWS_DEPLOY_ROLE_ARN (mincome-ai-wrapper repo)."
  value       = aws_iam_role.ai_wrapper_deploy.arn
}

output "frontend_deploy_role_arn" {
  description = "GitHub variable AWS_DEPLOY_ROLE_ARN (mincome-frontend repo)."
  value       = aws_iam_role.frontend_deploy.arn
}
