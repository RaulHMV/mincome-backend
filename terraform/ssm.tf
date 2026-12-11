# Lo que leen los workflows de despliegue, publicado en SSM Parameter Store en
# vez de copiado a mano: /mincome/production/<VARIABLE> (scripts/load-ssm-config.sh).

resource "aws_ssm_parameter" "backend_api_url" {
  name        = "/mincome/production/BACKEND_API_ENDPOINT"
  description = "Base URL of the backend HTTP API, without /api/v1 (not a secret)."
  type        = "String"
  value       = aws_apigatewayv2_api.backend.api_endpoint
}

# Lo que necesita el workflow Deploy de mincome-frontend: el build de Vite lleva
# estos valores (ninguno es secreto) y el deploy sube al bucket.
locals {
  web_deploy_config = {
    COGNITO_USER_POOL_ID = aws_cognito_user_pool.main.id
    COGNITO_CLIENT_ID    = aws_cognito_user_pool_client.web.id
    WEB_BUCKET           = aws_s3_bucket.web.bucket
    WEB_DISTRIBUTION_ID  = aws_cloudfront_distribution.web.id
    WEB_URL              = "https://${aws_cloudfront_distribution.web.domain_name}"
  }
}

resource "aws_ssm_parameter" "web_deploy" {
  for_each = local.web_deploy_config

  name  = "/mincome/production/${each.key}"
  type  = "String"
  value = each.value
}
