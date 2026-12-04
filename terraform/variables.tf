variable "aws_region" {
  description = "AWS region of every Mincome resource."
  type        = string
  default     = "us-east-2"
}

variable "vpc_cidr" {
  description = "CIDR of the Mincome VPC. It only has private subnets (no internet gateway, no NAT)."
  type        = string
  default     = "10.20.0.0/16"
}

variable "database_name" {
  description = "Logical PostgreSQL database that the TypeORM migrations populate."
  type        = string
  default     = "mincome"
}

variable "database_master_username" {
  description = "RDS master user. The backend connects as this user through RDS Proxy with an IAM token; its password lives in a Secrets Manager secret managed (and rotated) by RDS."
  type        = string
  default     = "mincome_admin"
}

variable "database_port" {
  description = "PostgreSQL port."
  type        = number
  default     = 5432
}

variable "database_engine_version" {
  description = "PostgreSQL major version."
  type        = string
  default     = "16"
}

variable "database_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t4g.micro"
}

variable "database_storage_gb" {
  description = "Allocated RDS storage in GiB."
  type        = number
  default     = 20
}

variable "database_multi_az" {
  description = "Standby replica in a second Availability Zone. It doubles the instance cost."
  type        = bool
  default     = false
}

variable "database_deletion_protection" {
  description = "Block deleting the RDS instance. Set to false only for throwaway environments."
  type        = bool
  default     = true
}

variable "database_skip_final_snapshot" {
  description = "Skip the final snapshot when the instance is deleted. Set to true only for throwaway environments."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "Days to keep the RDS logs in CloudWatch."
  type        = number
  default     = 30
}

variable "web_app_callback_urls" {
  description = "OAuth callback URLs of the web app client (only used if the hosted UI is enabled later)."
  type        = list(string)
  default     = ["http://localhost:5173/"]
}

variable "cognito_deletion_protection" {
  description = "Block deleting the Cognito user pool."
  type        = bool
  default     = true
}

variable "post_confirmation_lambda_arn" {
  description = "Backend `live` alias ARN (SAM output BackendFunctionAliasArn) used as the Cognito Post confirmation trigger. Empty until the backend is deployed once."
  type        = string
  default     = ""
}

variable "enable_database_access_endpoint" {
  description = "EC2 Instance Connect Endpoint + t4g.nano SSH bastion to reach PostgreSQL from a developer machine (DBeaver, scripts/db-tunnel.ps1). About US$4/month."
  type        = bool
  default     = true
}
