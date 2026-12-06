locals {
  use_secrets_manager     = var.credentials_store == "secretsmanager"
  credentials_name        = "/${var.cluster_name}/${var.namespace_name}/v2/postgres-credentials"
  postgresql_service_name = "${var.release_name}-postgresql"
  app_secret_name         = "${var.namespace_name}-postgres-credentials"
  auth_secret_name        = "${var.namespace_name}-postgres-auth"
  credentials_version     = time_static.credentials_rotation.unix
  credentials_tags = merge(var.tags, {
    Name        = "${var.cluster_name}-${var.namespace_name}-postgres-credentials"
    Application = "MGR-FAR"
  })
}

resource "time_static" "credentials_rotation" {}

ephemeral "random_password" "db" {
  length           = var.password_length
  special          = true
  override_special = var.password_override_special
}

ephemeral "random_password" "db_superuser" {
  length           = var.password_length
  special          = true
  override_special = var.password_override_special
}

locals {
  credentials_json = jsonencode({
    DB_HOST               = local.postgresql_service_name
    DB_PORT               = tostring(var.db_port)
    DB_DATABASE           = var.db_name
    DB_USERNAME           = var.db_username
    DB_PASSWORD           = coalesce(var.db_password_override, ephemeral.random_password.db.result)
    DB_SUPERUSER_PASSWORD = coalesce(var.db_superuser_password_override, ephemeral.random_password.db_superuser.result)
    DB_MAXPOOLSIZE        = var.db_max_pool_size
    DB_CHARSET            = var.db_charset
    DB_QUERYTIMEOUT       = var.db_query_timeout
  })
}

resource "aws_secretsmanager_secret" "postgres_credentials" {
  count       = local.use_secrets_manager ? 1 : 0
  name        = local.credentials_name
  description = "PostgreSQL credentials for ${var.namespace_name} in ${var.cluster_name} cluster"
  tags        = local.credentials_tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_secretsmanager_secret_version" "postgres_credentials" {
  count                    = local.use_secrets_manager ? 1 : 0
  secret_id                = aws_secretsmanager_secret.postgres_credentials[0].id
  secret_string_wo         = local.credentials_json
  secret_string_wo_version = local.credentials_version
}

resource "aws_ssm_parameter" "postgres_credentials" {
  count            = local.use_secrets_manager ? 0 : 1
  name             = local.credentials_name
  description      = "PostgreSQL credentials for ${var.namespace_name} in ${var.cluster_name} cluster"
  type             = "SecureString"
  value_wo         = local.credentials_json
  value_wo_version = local.credentials_version
  tags             = local.credentials_tags

  lifecycle {
    prevent_destroy = true
  }
}

ephemeral "aws_secretsmanager_secret_version" "postgres_credentials" {
  count     = local.use_secrets_manager ? 1 : 0
  secret_id = aws_secretsmanager_secret.postgres_credentials[0].id

  depends_on = [aws_secretsmanager_secret_version.postgres_credentials]
}

ephemeral "aws_ssm_parameter" "postgres_credentials" {
  count           = local.use_secrets_manager ? 0 : 1
  arn             = aws_ssm_parameter.postgres_credentials[0].arn
  with_decryption = true

  depends_on = [aws_ssm_parameter.postgres_credentials]
}

locals {
  credentials = jsondecode(one(concat(
    ephemeral.aws_secretsmanager_secret_version.postgres_credentials[*].secret_string,
    ephemeral.aws_ssm_parameter.postgres_credentials[*].value
  )))
}

# Connection settings for mgr-applications; the chart passes every key of this secret to the container environment.
resource "kubernetes_secret_v1" "app" {
  metadata {
    name      = local.app_secret_name
    namespace = var.namespace_name
  }

  data_wo = {
    DB_HOST         = local.credentials.DB_HOST
    DB_PORT         = local.credentials.DB_PORT
    DB_DATABASE     = local.credentials.DB_DATABASE
    DB_USERNAME     = local.credentials.DB_USERNAME
    DB_PASSWORD     = local.credentials.DB_PASSWORD
    DB_MAXPOOLSIZE  = local.credentials.DB_MAXPOOLSIZE
    DB_CHARSET      = local.credentials.DB_CHARSET
    DB_QUERYTIMEOUT = local.credentials.DB_QUERYTIMEOUT
  }
  data_wo_revision = local.credentials_version
}

# Passwords for the PostgreSQL chart; kept apart so the superuser password stays out of the application environment.
resource "kubernetes_secret_v1" "auth" {
  metadata {
    name      = local.auth_secret_name
    namespace = var.namespace_name
  }

  data_wo = {
    postgres-password = local.credentials.DB_SUPERUSER_PASSWORD
    password          = local.credentials.DB_PASSWORD
  }
  data_wo_revision = local.credentials_version
}
