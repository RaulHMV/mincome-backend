# Rol de ejecución de la Lambda de IA (mincome-ai-wrapper). Lo crea Terraform
# y no SAM para que su ARN exista antes de los dos despliegues: el backend lo
# conoce como AiWrapperRoleArn.
#
# La Lambda corre fuera de la VPC: llama a OpenAI y al API público del backend
# con el JWT del usuario, nunca a la base. Solo necesita escribir logs y leer
# el secreto de OpenAI.

locals {
  ai_wrapper_function_name = "mincome-ai-wrapper"
  ai_wrapper_function_arn  = "arn:${local.partition}:lambda:${var.aws_region}:${local.account_id}:function:${local.ai_wrapper_function_name}"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ai_wrapper_lambda" {
  name               = "mincome-ai-wrapper-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "ai_wrapper_logs" {
  statement {
    actions = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [
      "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/aws/lambda/${local.ai_wrapper_function_name}:*",
    ]
  }
}

resource "aws_iam_role_policy" "ai_wrapper_logs" {
  name   = "write-logs"
  role   = aws_iam_role.ai_wrapper_lambda.id
  policy = data.aws_iam_policy_document.ai_wrapper_logs.json
}

# La Lambda lee la clave de OpenAI al arrancar (cold start), así que rotarla
# no requiere redesplegar.
data "aws_iam_policy_document" "ai_wrapper_openai_secret" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.openai.arn]
  }
}

resource "aws_iam_role_policy" "ai_wrapper_openai_secret" {
  name   = "read-openai-secret"
  role   = aws_iam_role.ai_wrapper_lambda.id
  policy = data.aws_iam_policy_document.ai_wrapper_openai_secret.json
}
