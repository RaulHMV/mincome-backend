# Lo que leen los workflows de despliegue, publicado en SSM Parameter Store en
# vez de copiado a mano: /mincome/production/<VARIABLE> (scripts/load-ssm-config.sh).

resource "aws_ssm_parameter" "backend_api_url" {
  name        = "/mincome/production/BACKEND_API_ENDPOINT"
  description = "Base URL of the backend HTTP API, without /api/v1 (not a secret)."
  type        = "String"
  value       = aws_apigatewayv2_api.backend.api_endpoint
}
