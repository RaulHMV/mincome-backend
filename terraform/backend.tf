# La app: la Lambda de NestJS detrás de API Gateway HTTP API, el proceso diario
# y las alarmas. Sin CloudFormation ni SAM: todo es Terraform.
#
# Terraform crea la Lambda con un código de relleno y la configuración
# (variables de entorno, red, permisos). El código lo sube el workflow Deploy
# con `aws lambda update-function-code`, publica una versión, corre las
# migraciones con ella y solo entonces mueve el alias `live`, que es al que
# apuntan API Gateway, Cognito y el Scheduler. Por eso los cambios de código no
# pasan por `terraform apply`, y los cambios de configuración entran en el
# siguiente Deploy (que publica $LATEST).

locals {
  backend_function_name = "mincome-backend"
  backend_function_arn  = "arn:${local.partition}:lambda:${var.aws_region}:${local.account_id}:function:${local.backend_function_name}"

  # El front desplegado (si ya hay), Vite en desarrollo (contrato-api.md,
  # Infraestructura) y Capacitor Android. Permitir localhost no abre nada: la API
  # pide un JWT en el header Authorization, no cookies.
  # API Gateway solo acepta orígenes http(s): capacitor://localhost (iOS) se
  # rechaza al crear el API, así que la app de iOS debe usar CapacitorHttp
  # (peticiones nativas, sin CORS). La app sí acepta el origen en CORS_ORIGINS.
  # El front de CloudFront (frontend.tf) siempre; web_app_origin agrega un
  # dominio propio, si lo hay.
  web_origins      = compact(["https://${aws_cloudfront_distribution.web.domain_name}", var.web_app_origin])
  api_cors_origins = concat(local.web_origins, ["http://localhost:5173", "https://localhost"])
  app_cors_origins = concat(local.web_origins, ["http://localhost:5173", "capacitor://localhost", "https://localhost"])

  proxy_resource_id = element(split(":", aws_db_proxy.database.arn), 6)

  # Un método por ruta, no ANY: así API Gateway contesta el preflight de CORS
  # (OPTIONS) sin pasar por el autorizador ni por la Lambda.
  backend_routes = merge(
    { for method in ["GET", "POST", "PUT", "PATCH", "DELETE"] : "${method} /api/v1/{proxy+}" => "JWT" },
    { "GET /api/v1/health" = "NONE" },
    # Solo mincome-ai-wrapper, firmando con IAM (contrato §3.8). La Lambda
    # además revisa que el rol sea el de INTERNAL_CALLER_ROLE_ARNS.
    { for method in ["POST", "PATCH"] : "${method} /api/v1/internal/{proxy+}" => "AWS_IAM" },
  )
}

# Código de relleno: lo que atiende hasta el primer Deploy.
data "archive_file" "placeholder" {
  type        = "zip"
  output_path = "${path.module}/.placeholder-lambda.zip"

  source {
    filename = "lambda.js"
    content  = <<-JS
      exports.handler = async () => ({
        statusCode: 503,
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          error: { code: 'not_deployed', message: 'Todavía no se ha desplegado el código.', fields: null },
        }),
      });
    JS
  }
}

# --------------------------------------------------------------------- Rol

resource "aws_iam_role" "backend_lambda" {
  name               = "mincome-backend-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# Logs, interfaces de red de la VPC y X-Ray: las mismas administradas que ponía SAM.
resource "aws_iam_role_policy_attachment" "backend_lambda" {
  for_each = toset([
    "service-role/AWSLambdaBasicExecutionRole",
    "service-role/AWSLambdaVPCAccessExecutionRole",
    "AWSXrayWriteOnlyAccess",
  ])

  role       = aws_iam_role.backend_lambda.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/${each.value}"
}

data "aws_iam_policy_document" "backend_lambda" {
  # Token IAM para RDS Proxy: la Lambda no tiene contraseña de la base.
  statement {
    sid       = "ConnectToRdsProxyWithIamToken"
    actions   = ["rds-db:connect"]
    resources = ["arn:${local.partition}:rds-db:${var.aws_region}:${local.account_id}:dbuser:${local.proxy_resource_id}/${aws_db_instance.database.username}"]
  }

  # POST /chat invoca la Lambda de IA por el VPC endpoint de Lambda (no hay NAT).
  statement {
    sid       = "InvokeAiFunction"
    actions   = ["lambda:InvokeFunction"]
    resources = ["${local.ai_wrapper_function_arn}*"]
  }
}

resource "aws_iam_role_policy" "backend_lambda" {
  name   = "backend"
  role   = aws_iam_role.backend_lambda.id
  policy = data.aws_iam_policy_document.backend_lambda.json
}

# ------------------------------------------------------------------ Lambda

resource "aws_cloudwatch_log_group" "backend" {
  name              = "/aws/lambda/${local.backend_function_name}"
  retention_in_days = var.log_retention_days
}

# La llave de idempotencia va a la configuración de la Lambda (cifrada con KMS).
# Leerla en tiempo de ejecución necesitaría un VPC endpoint de Secrets Manager
# (no hay NAT). Se lee con el valor actual: las rotaciones se hacen fuera de
# Terraform y entran en el siguiente `terraform apply`.
data "aws_secretsmanager_secret_version" "idempotency_keys" {
  secret_id  = aws_secretsmanager_secret.idempotency_keys.id
  depends_on = [aws_secretsmanager_secret_version.idempotency_keys]
}

resource "aws_lambda_function" "backend" {
  function_name = local.backend_function_name
  description   = "mincome-backend API, Cognito trigger and jobs"
  role          = aws_iam_role.backend_lambda.arn
  runtime       = "nodejs24.x"
  handler       = "lambda.handler"
  architectures = ["arm64"]
  memory_size   = 1024
  # API Gateway corta a los 30 s; el margen es para {"job": "daily"} y las migraciones.
  timeout = 60

  filename         = data.archive_file.placeholder.output_path
  source_code_hash = data.archive_file.placeholder.output_base64sha256
  publish          = true

  reserved_concurrent_executions = var.backend_reserved_concurrency

  vpc_config {
    subnet_ids         = aws_subnet.private[*].id
    security_group_ids = [aws_security_group.backend_lambda.id]
  }

  tracing_config {
    mode = "Active"
  }

  # Texto: la app ya escribe una línea JSON por log (Logs Insights la lee) y el
  # filtro por nivel del formato JSON no entiende los niveles de Nest.
  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.backend.name
  }

  environment {
    variables = {
      NODE_ENV                    = "production"
      NODE_OPTIONS                = "--enable-source-maps"
      AUTH_MODE                   = "api-gateway"
      DB_HOST                     = aws_db_proxy.database.endpoint
      DB_NAME                     = aws_db_instance.database.db_name
      DB_USER                     = aws_db_instance.database.username
      DB_IAM_AUTH                 = "true"
      DB_SSL                      = "true"
      COGNITO_USER_POOL_ID        = aws_cognito_user_pool.main.id
      COGNITO_CLIENT_IDS          = aws_cognito_user_pool_client.web.id
      CORS_ORIGINS                = join(",", local.app_cors_origins)
      INTERNAL_CALLER_ROLE_ARNS   = aws_iam_role.ai_wrapper_lambda.arn
      AI_TRANSPORT                = "lambda"
      AI_FUNCTION_ARN             = "${local.ai_wrapper_function_arn}:live"
      IDEMPOTENCY_ENCRYPTION_KEYS = data.aws_secretsmanager_secret_version.idempotency_keys.secret_string
    }
  }

  # El código lo despliega el workflow Deploy.
  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }

  depends_on = [
    aws_iam_role_policy_attachment.backend_lambda,
    aws_iam_role_policy.backend_lambda,
    aws_cloudwatch_log_group.backend,
  ]
}

# El workflow Deploy mueve el alias después de las migraciones; Terraform solo
# lo crea. Regresar a una versión anterior es mover el alias.
resource "aws_lambda_alias" "backend_live" {
  name             = "live"
  function_name    = aws_lambda_function.backend.function_name
  function_version = aws_lambda_function.backend.version

  lifecycle {
    ignore_changes = [function_version]
  }
}

# El trigger se conecta en el user pool (post_confirmation_lambda_arn); esto
# solo deja a ese pool invocarla.
resource "aws_lambda_permission" "backend_cognito" {
  statement_id   = "AllowCognitoPostConfirmation"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.backend.function_name
  qualifier      = aws_lambda_alias.backend_live.name
  principal      = "cognito-idp.amazonaws.com"
  source_arn     = aws_cognito_user_pool.main.arn
  source_account = local.account_id
}

# --------------------------------------------------------------- API Gateway

resource "aws_apigatewayv2_api" "backend" {
  name          = local.backend_function_name
  description   = "Mincome API"
  protocol_type = "HTTP"

  # API Gateway contesta el preflight sin invocar la Lambda.
  cors_configuration {
    allow_origins  = local.api_cors_origins
    allow_methods  = ["GET", "POST", "PUT", "PATCH", "DELETE"]
    allow_headers  = ["authorization", "content-type", "accept-language", "idempotency-key"]
    expose_headers = ["idempotent-replayed", "retry-after"]
    max_age        = 600
  }
}

resource "aws_apigatewayv2_authorizer" "cognito" {
  api_id           = aws_apigatewayv2_api.backend.id
  name             = "cognito"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = "https://${aws_cognito_user_pool.main.endpoint}"
    audience = [aws_cognito_user_pool_client.web.id]
  }
}

resource "aws_apigatewayv2_integration" "backend" {
  api_id                 = aws_apigatewayv2_api.backend.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_alias.backend_live.invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000
}

resource "aws_apigatewayv2_route" "backend" {
  for_each = local.backend_routes

  api_id             = aws_apigatewayv2_api.backend.id
  route_key          = each.key
  target             = "integrations/${aws_apigatewayv2_integration.backend.id}"
  authorization_type = each.value
  authorizer_id      = each.value == "JWT" ? aws_apigatewayv2_authorizer.cognito.id : null
}

resource "aws_cloudwatch_log_group" "api_access" {
  name              = "/aws/apigateway/${local.backend_function_name}-access"
  retention_in_days = var.log_retention_days
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.backend.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = var.api_throttling_rate_limit
    throttling_burst_limit = var.api_throttling_burst_limit
  }

  # Sin datos personales: ni correo ni claims, solo el request y su resultado.
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    format = jsonencode({
      requestId            = "$context.requestId"
      ip                   = "$context.identity.sourceIp"
      time                 = "$context.requestTime"
      routeKey             = "$context.routeKey"
      status               = "$context.status"
      latencyMs            = "$context.responseLatency"
      integrationLatencyMs = "$context.integrationLatency"
      responseLength       = "$context.responseLength"
      authorizerError      = "$context.authorizer.error"
      integrationError     = "$context.integrationErrorMessage"
    })
  }
}

resource "aws_lambda_permission" "backend_api" {
  statement_id  = "AllowHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.backend.function_name
  qualifier     = aws_lambda_alias.backend_live.name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.backend.execution_arn}/*/*"
}

# ----------------------------------------------------------- Proceso diario

resource "aws_sqs_queue" "daily_job_dlq" {
  name                      = "${local.backend_function_name}-daily-job-dlq"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600
}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "backend_scheduler" {
  name               = "mincome-backend-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "backend_scheduler" {
  statement {
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_alias.backend_live.arn]
  }

  statement {
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.daily_job_dlq.arn]
  }
}

resource "aws_iam_role_policy" "backend_scheduler" {
  name   = "invoke-daily-job"
  role   = aws_iam_role.backend_scheduler.id
  policy = data.aws_iam_policy_document.backend_scheduler.json
}

# Recurrentes y limpieza de llaves de idempotencia (§3.7), poco después de
# medianoche en la zona por omisión de los usuarios.
resource "aws_scheduler_schedule" "daily_job" {
  name                         = "${local.backend_function_name}-daily-job"
  description                  = "mincome-backend daily job"
  schedule_expression          = "cron(15 0 * * ? *)"
  schedule_expression_timezone = "America/Mexico_City"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_alias.backend_live.arn
    role_arn = aws_iam_role.backend_scheduler.arn
    input    = jsonencode({ job = "daily" })

    retry_policy {
      maximum_retry_attempts       = 2
      maximum_event_age_in_seconds = 3600
    }

    # Si los reintentos fallan, el evento queda aquí y suena la alarma.
    dead_letter_config {
      arn = aws_sqs_queue.daily_job_dlq.arn
    }
  }

  depends_on = [aws_iam_role_policy.backend_scheduler]
}

# ------------------------------------------------------------------ Alarmas

resource "aws_sns_topic" "alarms" {
  name              = "mincome-alarms"
  kms_master_key_id = "alias/aws/sns"
}

resource "aws_sns_topic_subscription" "alarm_email" {
  count = var.alarm_email == "" ? 0 : 1

  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

locals {
  alarms = {
    backend-errors = {
      description = "The backend Lambda threw errors (unhandled, timeouts or out of memory)."
      namespace   = "AWS/Lambda"
      metric      = "Errors"
      dimensions  = { FunctionName = aws_lambda_function.backend.function_name }
      statistic   = "Sum"
      threshold   = 1
    }
    backend-throttles = {
      description = "The backend Lambda ran out of concurrency."
      namespace   = "AWS/Lambda"
      metric      = "Throttles"
      dimensions  = { FunctionName = aws_lambda_function.backend.function_name }
      statistic   = "Sum"
      threshold   = 1
    }
    api-5xx = {
      description = "The API answered 5xx (internal_error, Lambda failures or timeouts)."
      namespace   = "AWS/ApiGateway"
      metric      = "5xx"
      dimensions  = { ApiId = aws_apigatewayv2_api.backend.id }
      statistic   = "Sum"
      threshold   = 5
    }
    daily-job-failed = {
      description = "The daily job failed after its retries and its event is in the dead-letter queue."
      namespace   = "AWS/SQS"
      metric      = "ApproximateNumberOfMessagesVisible"
      dimensions  = { QueueName = aws_sqs_queue.daily_job_dlq.name }
      statistic   = "Maximum"
      threshold   = 1
    }
    ai-wrapper-errors = {
      description = "The AI Lambda threw errors (unhandled, timeouts or out of memory)."
      namespace   = "AWS/Lambda"
      metric      = "Errors"
      dimensions  = { FunctionName = aws_lambda_function.ai_wrapper.function_name }
      statistic   = "Sum"
      threshold   = 1
    }
    ai-wrapper-throttles = {
      description = "The AI Lambda ran out of concurrency."
      namespace   = "AWS/Lambda"
      metric      = "Throttles"
      dimensions  = { FunctionName = aws_lambda_function.ai_wrapper.function_name }
      statistic   = "Sum"
      threshold   = 1
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "mincome" {
  for_each = local.alarms

  alarm_name          = "mincome-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
}
