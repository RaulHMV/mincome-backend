# Autenticación (RNF2): user pool con correo como usuario, un app client
# público para el front (SRP, sin secreto) y el grupo `premium`, que el backend
# lee del token (cognito:groups) y sincroniza con usuarios.plan_id.

resource "aws_cognito_user_pool" "main" {
  name                = "mincome"
  username_attributes = ["email"]
  deletion_protection = var.cognito_deletion_protection ? "ACTIVE" : "INACTIVE"

  auto_verified_attributes = ["email"]

  username_configuration {
    case_sensitive = false
  }

  password_policy {
    minimum_length                   = 8
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = false
    temporary_password_validity_days = 7
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  schema {
    name                = "email"
    attribute_data_type = "String"
    required            = true
    mutable             = true

    string_attribute_constraints {
      min_length = 5
      max_length = 254
    }
  }

  schema {
    name                = "name"
    attribute_data_type = "String"
    required            = true
    mutable             = true

    string_attribute_constraints {
      min_length = 1
      max_length = 100
    }
  }

  # El backend lo lee como custom:terminos_version (src/auth/cognito-claims.ts).
  schema {
    name                     = "terminos_version"
    attribute_data_type      = "String"
    developer_only_attribute = false
    mutable                  = true
    required                 = false

    string_attribute_constraints {
      min_length = 1
      max_length = 20
    }
  }

  verification_message_template {
    default_email_option = "CONFIRM_WITH_CODE"
    email_subject        = "Tu código de Mincome"
    email_message        = "Tu código de verificación es {####}"
  }

  # Post confirmation crea la fila en usuarios. Apunta al alias de la Lambda del
  # backend, que depende de este user pool (su id va en su configuración): por
  # eso el ARN entra en una segunda pasada, que el workflow Infra hace solo.
  dynamic "lambda_config" {
    for_each = var.post_confirmation_lambda_arn == "" ? [] : [1]
    content {
      post_confirmation = var.post_confirmation_lambda_arn
    }
  }

  # El esquema de un user pool no se puede cambiar después de crearlo.
  lifecycle {
    ignore_changes = [schema]
  }
}

resource "aws_cognito_user_pool_client" "web" {
  name         = "mincome-web"
  user_pool_id = aws_cognito_user_pool.main.id

  generate_secret               = false
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  # USER_PASSWORD_AUTH: login de una sola petición para Insomnia/scripts
  # (insomnia/mincome-backend.json). El frontend sigue usando SRP.
  explicit_auth_flows = [
    "ALLOW_USER_SRP_AUTH",
    "ALLOW_USER_PASSWORD_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH",
  ]

  access_token_validity  = 60
  id_token_validity      = 60
  refresh_token_validity = 30

  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }

  supported_identity_providers = ["COGNITO"]
  callback_urls                = var.web_app_callback_urls

  read_attributes  = ["email", "email_verified", "name", "custom:terminos_version"]
  write_attributes = ["email", "name", "custom:terminos_version"]
}

resource "aws_cognito_user_group" "premium" {
  name         = "premium"
  user_pool_id = aws_cognito_user_pool.main.id
  description  = "Usuarios con plan premium: acceso a Piggy (asistente de IA)."
}
