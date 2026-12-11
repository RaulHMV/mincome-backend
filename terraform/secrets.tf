# Secretos de la app. Terraform los lee al aplicar para ponerlos en la
# configuración de las Lambdas (terraform/backend.tf y ai-wrapper.tf).

# Llaves AES-256-GCM de las respuestas guardadas por Idempotency-Key
# (IDEMPOTENCY_ENCRYPTION_KEYS). El valor es la lista separada por comas, la
# más nueva primero; para rotar, antepón una llave nueva y vuelve a desplegar.
resource "random_password" "idempotency_key" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "idempotency_keys" {
  name                    = "mincome/backend/idempotency-keys"
  description             = "IDEMPOTENCY_ENCRYPTION_KEYS of mincome-backend (comma separated, newest first)."
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "idempotency_keys" {
  secret_id     = aws_secretsmanager_secret.idempotency_keys.id
  secret_string = random_password.idempotency_key.result

  # Las rotaciones se hacen fuera de Terraform.
  lifecycle {
    ignore_changes = [secret_string]
  }
}

# La llave de OpenAI no pasa por Terraform ni por GitHub. Se crea con un valor
# de relleno; ponle el real una vez (ver README.md):
#   aws secretsmanager put-secret-value --secret-id mincome/ai-wrapper/openai \
#     --secret-string '{"OPENAI_API_KEY":"sk-..."}'
resource "aws_secretsmanager_secret" "openai" {
  name                    = "mincome/ai-wrapper/openai"
  description             = "OpenAI API key of mincome-ai-wrapper. JSON: {\"OPENAI_API_KEY\": \"sk-...\"}."
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "openai" {
  secret_id     = aws_secretsmanager_secret.openai.id
  secret_string = jsonencode({ OPENAI_API_KEY = "replace-me" })

  lifecycle {
    ignore_changes = [secret_string]
  }
}
