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
  description = "Days to keep the RDS, Lambda and API logs in CloudWatch."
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
  description = "Backend `live` alias ARN used as the Cognito Post confirmation trigger. Empty until the backend Lambda exists: the Infra workflow fills it in by itself right after the first apply."
  type        = string
  default     = ""
}

variable "web_app_origin" {
  description = "Extra https origin for CORS, e.g. https://app.example.com if the front gets its own domain. The CloudFront URL (frontend.tf), http://localhost:5173 (Vite) and https://localhost (Capacitor Android) are always allowed."
  type        = string
  default     = ""

  validation {
    condition     = var.web_app_origin == "" || (can(regex("^https://[^/]+$", var.web_app_origin)) && var.web_app_origin != "https://localhost")
    error_message = "Use https://host without a path, and not https://localhost (it is always allowed)."
  }
}

variable "alarm_email" {
  description = "Address that receives the alarms. Empty creates the alarms without notifications."
  type        = string
  default     = ""
}

variable "backend_reserved_concurrency" {
  description = "Cap on concurrent backend instances to protect the database. -1 reserves nothing (new accounts only have 10 in total)."
  type        = number
  default     = -1
}

variable "api_throttling_rate_limit" {
  description = "Steady requests per second across the API."
  type        = number
  default     = 50
}

variable "api_throttling_burst_limit" {
  type    = number
  default = 100
}

variable "openai_model" {
  type    = string
  default = "gpt-4o-mini"
}

variable "openai_base_url" {
  description = "Any OpenAI-compatible provider (e.g. Gemini). Empty uses OpenAI."
  type        = string
  default     = ""
}

variable "enable_database_access_endpoint" {
  description = "EC2 Instance Connect Endpoint + t4g.nano SSH bastion to reach PostgreSQL from a developer machine (DBeaver, scripts/db-tunnel.ps1). About US$4/month."
  type        = bool
  default     = true
}
