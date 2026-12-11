# Cada salida es una variable del ambiente `production` en GitHub (README.md).

output "aws_region" {
  description = "AWS_REGION (both repos)."
  value       = var.aws_region
}

output "private_subnet_ids" {
  description = "PRIVATE_SUBNET_IDS (backend), comma separated."
  value       = join(",", aws_subnet.private[*].id)
}

output "backend_lambda_security_group_id" {
  description = "LAMBDA_SECURITY_GROUP_ID (backend)."
  value       = aws_security_group.backend_lambda.id
}

output "database_proxy_endpoint" {
  description = "DATABASE_PROXY_ENDPOINT (backend): DB_HOST of the backend Lambda."
  value       = aws_db_proxy.database.endpoint
}

output "database_proxy_resource_id" {
  description = "DATABASE_PROXY_RESOURCE_ID (backend): prx-... id for rds-db:connect."
  value       = element(split(":", aws_db_proxy.database.arn), 6)
}

output "database_name" {
  description = "Logical database (DB_NAME of the backend Lambda)."
  value       = aws_db_instance.database.db_name
}

output "database_user" {
  description = "DATABASE_USER (backend): PostgreSQL user the backend connects as through the proxy."
  value       = aws_db_instance.database.username
}

output "database_endpoint" {
  description = "Private RDS endpoint (admin access only from inside the VPC)."
  value       = aws_db_instance.database.address
}

output "database_master_secret_arn" {
  description = "Secrets Manager secret with the master password (managed and rotated by RDS)."
  value       = local.database_master_secret_arn
}

output "cognito_user_pool_id" {
  description = "COGNITO_USER_POOL_ID (both repos) and VITE_COGNITO_USER_POOL_ID of the frontend."
  value       = aws_cognito_user_pool.main.id
}

output "cognito_client_ids" {
  description = "COGNITO_CLIENT_IDS (both repos) and VITE_COGNITO_CLIENT_ID of the frontend."
  value       = aws_cognito_user_pool_client.web.id
}

output "idempotency_keys_secret_arn" {
  description = "IDEMPOTENCY_KEYS_SECRET_ARN (backend)."
  value       = aws_secretsmanager_secret.idempotency_keys.arn
}

output "openai_secret_arn" {
  description = "OPENAI_SECRET_ARN (ai-wrapper). Put the real key in it once."
  value       = aws_secretsmanager_secret.openai.arn
}

output "ai_wrapper_role_arn" {
  description = "AI_WRAPPER_ROLE_ARN (backend) and LAMBDA_ROLE_ARN (ai-wrapper)."
  value       = aws_iam_role.ai_wrapper_lambda.arn
}

output "ai_function_arn" {
  description = "AI_FUNCTION_ARN (backend): alias `live` of the AI Lambda (created in ai-wrapper.tf)."
  value       = "${local.ai_wrapper_function_arn}:live"
}

output "database_access_endpoint_id" {
  description = "EC2 Instance Connect Endpoint for the DBeaver tunnel (scripts/db-tunnel.ps1)."
  value       = one(aws_ec2_instance_connect_endpoint.database_access[*].id)
}

output "database_bastion_instance_id" {
  description = "SSH bastion behind the EICE used by scripts/db-tunnel.ps1."
  value       = one(aws_instance.database_bastion[*].id)
}

output "api_url" {
  description = "Base URL of the API (VITE_API_URL in the front, without /api/v1)."
  value       = aws_apigatewayv2_api.backend.api_endpoint
}

output "backend_function_name" {
  value = aws_lambda_function.backend.function_name
}

output "alarm_topic_arn" {
  value = aws_sns_topic.alarms.arn
}

output "web_url" {
  description = "URL of the web app (CloudFront)."
  value       = "https://${aws_cloudfront_distribution.web.domain_name}"
}

output "web_bucket" {
  value = aws_s3_bucket.web.bucket
}
