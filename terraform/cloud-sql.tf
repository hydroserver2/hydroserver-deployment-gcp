# ---------------------------------
# GCP Cloud SQL Database
# ---------------------------------

resource "google_sql_database_instance" "hydroserver_postgresql" {
  name                = "hs-${var.environment}"
  database_version    = var.cloud_sql_database_version
  region              = var.gcp_region
  deletion_protection = var.prevent_data_deletion

  settings {
    tier      = var.cloud_sql_tier
    edition   = var.cloud_sql_edition
    disk_size = var.cloud_sql_disk_size

    deletion_protection_enabled = var.prevent_data_deletion

    # Cloud SQL doesn't receive the provider's default_labels, so they're repeated here.
    user_labels = {
      "project"                 = var.gcp_project_label
      "hydroserver-environment" = var.environment
      "hydroserver-managed-by"  = "terraform"
    }

    ip_configuration {
      ipv4_enabled = true
      ssl_mode     = "TRUSTED_CLIENT_CERTIFICATE_REQUIRED"
    }

    backup_configuration {
      enabled            = var.cloud_sql_backup_enabled
      binary_log_enabled = false
      start_time         = "19:00"

      backup_retention_settings {
        retained_backups = var.cloud_sql_backup_count
      }
    }

    password_validation_policy {
      enable_password_policy = true
      min_length             = 12
      complexity             = "COMPLEXITY_DEFAULT"
    }

    database_flags {
      name  = "log_statement"
      value = "ddl"
    }
    database_flags {
      name  = "log_min_duration_statement"
      value = "1000"
    }
    database_flags {
      name  = "log_line_prefix"
      value = "%m [%p] %l %u %d %r %a %t %v %c "
    }
  }
}

resource "null_resource" "create_hydroserver_database" {
  provisioner "local-exec" {
    command = <<-EOT
      gcloud sql databases describe ${local.database_name} \
        --instance=${google_sql_database_instance.hydroserver_postgresql.name} \
        --project=${var.gcp_project_id} >/dev/null 2>&1 || \
      gcloud sql databases create ${local.database_name} \
        --instance=${google_sql_database_instance.hydroserver_postgresql.name} \
        --project=${var.gcp_project_id}
    EOT
  }

  depends_on = [google_sql_database_instance.hydroserver_postgresql]
}

resource "null_resource" "create_hydroserver_user" {
  provisioner "local-exec" {
    command = <<-EOT
      gcloud sql users describe ${local.database_admin_username} \
        --instance=${google_sql_database_instance.hydroserver_postgresql.name} \
        --project=${var.gcp_project_id} >/dev/null 2>&1 || \
      gcloud sql users create ${local.database_admin_username} \
        --instance=${google_sql_database_instance.hydroserver_postgresql.name} \
        --password='${local.database_admin_password}' \
        --project=${var.gcp_project_id}
    EOT
  }

  depends_on = [null_resource.create_hydroserver_database]
}


# ---------------------------------
# GCP Cloud SQL Database Secrets
# ---------------------------------

resource "random_password" "hydroserver_database_user_password" {
  length           = 15
  upper            = true
  min_upper        = 1
  lower            = true
  min_lower        = 1
  numeric          = true
  min_numeric      = 1
  special          = true
  min_special      = 1
  override_special = "-_~*"
}

resource "random_password" "hydroserver_secret_key" {
  length           = 50
  special          = true
  upper            = true
  lower            = true
  numeric          = true
  override_special = "!@#$%^&*()-_=+{}[]|:;\"'<>,.?/"
}

locals {
  database_name           = "hydroserver"
  database_admin_username = "hsdbadmin"
  database_admin_password = "a${random_password.hydroserver_database_user_password.result}"
  database_url            = "postgresql://${local.database_admin_username}:${local.database_admin_password}@/${local.database_name}?host=/cloudsql/${google_sql_database_instance.hydroserver_postgresql.connection_name}"
}

resource "google_secret_manager_secret" "hydroserver_database_url" {
  secret_id = "hs-${var.environment}-database-url"
  replication {
    user_managed {
      replicas {
        location = var.gcp_region
      }
    }
  }
}

resource "google_secret_manager_secret_version" "hydroserver_database_url_value" {
  secret      = google_secret_manager_secret.hydroserver_database_url.id
  secret_data = local.database_url
}

resource "google_secret_manager_secret" "hydroserver_secret_key" {
  secret_id = "hs-${var.environment}-secret-key"
  replication {
    user_managed {
      replicas {
        location = var.gcp_region
      }
    }
  }
}

resource "google_secret_manager_secret_version" "hydroserver_secret_key_value" {
  secret      = google_secret_manager_secret.hydroserver_secret_key.id
  secret_data = random_password.hydroserver_secret_key.result
}

resource "tls_private_key" "hydroserver_idp_oidc" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "google_secret_manager_secret" "hydroserver_idp_oidc_private_key" {
  secret_id = "hs-${var.environment}-idp-oidc-private-key"
  replication {
    user_managed {
      replicas {
        location = var.gcp_region
      }
    }
  }
}

resource "google_secret_manager_secret_version" "hydroserver_idp_oidc_private_key_value" {
  secret      = google_secret_manager_secret.hydroserver_idp_oidc_private_key.id
  secret_data = tls_private_key.hydroserver_idp_oidc.private_key_pem_pkcs8
}

resource "google_secret_manager_secret" "hydroserver_database_password" {
  secret_id = "hs-${var.environment}-database-password"
  replication {
    user_managed {
      replicas {
        location = var.gcp_region
      }
    }
  }
}

resource "google_secret_manager_secret_version" "hydroserver_database_password_value" {
  secret      = google_secret_manager_secret.hydroserver_database_password.id
  secret_data = local.database_admin_password
}
