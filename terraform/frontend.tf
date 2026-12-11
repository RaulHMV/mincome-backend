# El front (React + Vite): archivos estáticos en un bucket S3 privado, servidos
# por CloudFront con HTTPS. Terraform crea la infraestructura; el workflow
# Deploy de mincome-frontend solo sube los archivos (aws s3 sync).
#
# Sin dominio propio: la URL es https://<id>.cloudfront.net (certificado de
# CloudFront). Un dominio propio necesitaría un certificado de ACM en us-east-1.

locals {
  web_bucket_name = "mincome-frontend-${local.account_id}"
}

resource "aws_s3_bucket" "web" {
  bucket = local.web_bucket_name
}

resource "aws_s3_bucket_public_access_block" "web" {
  bucket                  = aws_s3_bucket.web.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "web" {
  bucket = aws_s3_bucket.web.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Origin Access Control: solo esta distribución puede leer el bucket.
resource "aws_cloudfront_origin_access_control" "web" {
  name                              = "mincome-frontend"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# Políticas administradas de AWS.
data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_response_headers_policy" "security" {
  name = "Managed-SecurityHeadersPolicy"
}

resource "aws_cloudfront_distribution" "web" {
  enabled             = true
  comment             = "Mincome web app"
  default_root_object = "index.html"
  price_class         = "PriceClass_100"
  http_version        = "http2and3"

  origin {
    domain_name              = aws_s3_bucket.web.bucket_regional_domain_name
    origin_id                = "web-bucket"
    origin_access_control_id = aws_cloudfront_origin_access_control.web.id
  }

  # Nada se guarda en CloudFront salvo /assets/*: así "/", index.html y las
  # rutas de React Router siempre traen la versión recién desplegada.
  default_cache_behavior {
    target_origin_id           = "web-bucket"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security.id
  }

  # Vite pone el hash en el nombre de lo que va en /assets: se guarda mucho tiempo.
  ordered_cache_behavior {
    path_pattern               = "/assets/*"
    target_origin_id           = "web-bucket"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security.id
  }

  # React Router: una ruta como /tarjetas no existe como archivo; S3 contesta
  # 403 y se devuelve index.html para que la app la resuelva.
  custom_error_response {
    error_code            = 403
    response_code         = 200
    response_page_path    = "/index.html"
    error_caching_min_ttl = 0
  }

  custom_error_response {
    error_code            = 404
    response_code         = 200
    response_page_path    = "/index.html"
    error_caching_min_ttl = 0
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

data "aws_iam_policy_document" "web_bucket" {
  statement {
    sid       = "ReadFromThisDistributionOnly"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.web.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.web.arn]
    }
  }

  statement {
    sid       = "TlsOnly"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.web.arn, "${aws_s3_bucket.web.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "web" {
  bucket     = aws_s3_bucket.web.id
  policy     = data.aws_iam_policy_document.web_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.web]
}

# ------------------------------------------------------------ APK de Android
# La llave que firma el APK que se descarga desde el front (/downloads/mincome.apk).
# Siempre la misma: Android solo instala una versión nueva encima de la anterior
# si viene firmada con la misma llave y el mismo certificado. Terraform la
# genera, la guarda en Secrets Manager y el workflow Deploy de mincome-frontend
# la lee para firmar. Si se pierde o se regenera, quien ya tenga la app tendrá
# que desinstalarla antes de instalar la nueva.
resource "tls_private_key" "android_signing" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "android_signing" {
  private_key_pem = tls_private_key.android_signing.private_key_pem

  subject {
    common_name  = "Mincome"
    organization = "Mincome"
    country      = "MX"
  }

  # Google pide al menos 25 años para una llave de firma; con 30 nunca se renueva.
  validity_period_hours = 24 * 365 * 30
  early_renewal_hours   = 0
  allowed_uses          = ["digital_signature"]
}

resource "aws_secretsmanager_secret" "android_signing" {
  name                    = "mincome/frontend/android-signing"
  description             = "Key and certificate (PEM, JSON) that sign the Android APK of mincome-frontend."
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "android_signing" {
  secret_id = aws_secretsmanager_secret.android_signing.id
  secret_string = jsonencode({
    privateKeyPem  = tls_private_key.android_signing.private_key_pem
    certificatePem = tls_self_signed_cert.android_signing.cert_pem
  })
}
