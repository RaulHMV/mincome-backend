# Lo que necesitan los workflows de despliegue (los de este repo y los de
# mincome-ai-wrapper), publicado en SSM Parameter Store en vez de copiado a mano
# a deploy/production.env. El nombre es el de la variable que lee el workflow:
# /mincome/production/<VARIABLE> (scripts/load-ssm-config.sh).
#
# BACKEND_API_URL y POST_CONFIRMATION_LAMBDA_ARN no están aquí: los publica el
# despliegue del backend, porque salen de su stack.

locals {
  deploy_parameters = {
    PRIVATE_SUBNET_IDS          = join(",", aws_subnet.private[*].id)
    LAMBDA_SECURITY_GROUP_ID    = aws_security_group.backend_lambda.id
    DATABASE_PROXY_ENDPOINT     = aws_db_proxy.database.endpoint
    DATABASE_PROXY_RESOURCE_ID  = element(split(":", aws_db_proxy.database.arn), 6)
    DATABASE_USER               = aws_db_instance.database.username
    COGNITO_USER_POOL_ID        = aws_cognito_user_pool.main.id
    COGNITO_CLIENT_IDS          = aws_cognito_user_pool_client.web.id
    IDEMPOTENCY_KEYS_SECRET_ARN = aws_secretsmanager_secret.idempotency_keys.arn
    # El mismo rol, con el nombre que le da cada repo.
    AI_WRAPPER_ROLE_ARN = aws_iam_role.ai_wrapper_lambda.arn
    LAMBDA_ROLE_ARN     = aws_iam_role.ai_wrapper_lambda.arn
    AI_FUNCTION_ARN     = "${local.ai_wrapper_function_arn}:live"
    OPENAI_SECRET_ARN   = aws_secretsmanager_secret.openai.arn
  }
}

resource "aws_ssm_parameter" "deploy" {
  for_each = local.deploy_parameters

  name        = "/mincome/production/${each.key}"
  description = "Value of ${each.key} for the deploy workflows (not a secret)."
  type        = "String"
  value       = each.value
}
