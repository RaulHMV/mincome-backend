# Rol de ejecución de la Lambda de IA (mincome-ai-wrapper). Lo crea Terraform
# para que su ARN exista antes de las dos Lambdas: el backend lo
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

# La Lambda en sí, sin VPC: llama a OpenAI, a las llaves públicas de Cognito y
# al API público del backend, por internet. Solo la invoca el backend (con
# lambda:InvokeFunction sobre el alias `live`, por el VPC endpoint de Lambda):
# no tiene API Gateway ni URL pública.
#
# Igual que el backend, Terraform la crea con un código de relleno y la
# configuración; el código lo sube el workflow Deploy de mincome-ai-wrapper,
# que publica una versión, la prueba y mueve el alias.

resource "aws_cloudwatch_log_group" "ai_wrapper" {
  name              = "/aws/lambda/${local.ai_wrapper_function_name}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "ai_wrapper" {
  function_name = local.ai_wrapper_function_name
  description   = "Mincome AI assistant API, invoked by mincome-backend"
  role          = aws_iam_role.ai_wrapper_lambda.arn
  runtime       = "nodejs24.x"
  handler       = "lambda.handler"
  architectures = ["arm64"]
  memory_size   = 1024
  # La app se rinde a los 22 s (CHAT_TIMEOUT_MS) y el backend a los 25 s.
  timeout = 28

  filename         = data.archive_file.placeholder.output_path
  source_code_hash = data.archive_file.placeholder.output_base64sha256
  publish          = true

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.ai_wrapper.name
  }

  environment {
    variables = merge(
      {
        NODE_ENV             = "production"
        NODE_OPTIONS         = "--enable-source-maps"
        BACKEND_API_URL      = aws_apigatewayv2_api.backend.api_endpoint
        COGNITO_USER_POOL_ID = aws_cognito_user_pool.main.id
        COGNITO_CLIENT_IDS   = aws_cognito_user_pool_client.web.id
        # La app lee OPENAI_API_KEY de este secreto al arrancar: una llave
        # nueva no necesita redespliegue (las instancias nuevas la toman).
        OPENAI_SECRET_ARN = aws_secretsmanager_secret.openai.arn
        OPENAI_MODEL      = var.openai_model
      },
      var.openai_base_url == "" ? {} : { OPENAI_BASE_URL = var.openai_base_url },
    )
  }

  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }

  depends_on = [
    aws_iam_role_policy.ai_wrapper_logs,
    aws_iam_role_policy.ai_wrapper_openai_secret,
    aws_cloudwatch_log_group.ai_wrapper,
  ]
}

# El backend invoca este alias (AI_FUNCTION_ARN).
resource "aws_lambda_alias" "ai_wrapper_live" {
  name             = "live"
  function_name    = aws_lambda_function.ai_wrapper.function_name
  function_version = aws_lambda_function.ai_wrapper.version

  lifecycle {
    ignore_changes = [function_version]
  }
}
