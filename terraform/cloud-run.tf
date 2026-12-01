locals {
  hydroserver_image = "${var.gcp_region}-docker.pkg.dev/${var.gcp_project_id}/hs-${var.environment}/hydroserver:${var.hydroserver_version}"
  celery_enabled    = lower(var.celery_enabled) == "true"
  redis_address     = local.celery_enabled ? "${google_redis_instance.hydroserver_redis[0].host}:${google_redis_instance.hydroserver_redis[0].port}" : ""

  # Environment variables passed to every HydroServer container.
  hydroserver_common_env = merge(
    {
      # Networking / security
      STRICT_SECURITY      = "True"
      PROXY_BASE_URL       = var.proxy_base_url
      SAME_ORIGIN_FRONTEND = "True"
      CSRF_TRUSTED_ORIGINS = var.csrf_trusted_origins
      ALLOWED_HOSTS        = var.allowed_hosts
      DEBUG                = var.debug_enabled
      NOINDEX              = var.noindex_enabled
      SESSION_COOKIE_NAME  = var.session_cookie_name

      # Background tasks
      CELERY_ENABLED = var.celery_enabled

      # Storage
      USE_CLOUD_SQL_AUTH_PROXY = "true"
      STATIC_STORAGE_BACKEND   = "storages.backends.gcloud.GoogleCloudStorage"
      STATIC_STORAGE_OPTIONS = jsonencode({
        bucket_name = google_storage_bucket.hydroserver_static_bucket.name
        project_id  = var.gcp_project_id
        location    = "static"
        default_acl = "publicRead"
      })
      MEDIA_STORAGE_BACKEND = "storages.backends.gcloud.GoogleCloudStorage"
      MEDIA_STORAGE_OPTIONS = jsonencode({
        bucket_name = google_storage_bucket.hydroserver_media_bucket.name
        project_id  = var.gcp_project_id
        location    = "media"
        default_acl = "publicRead"
      })
      MEDIA_STORAGE_ENABLED = var.media_storage_enabled

      # Rate limiting
      API_RATE_LIMITS     = var.api_rate_limits
      ACCOUNT_RATE_LIMITS = var.account_rate_limits

      # Accounts / auth
      ACCOUNT_SIGNUP_ENABLED    = var.account_signup_enabled
      ACCOUNT_OWNERSHIP_ENABLED = var.account_ownership_enabled
      SOCIALACCOUNT_SIGNUP_ONLY = var.socialaccount_signup_only
      IDP_OIDC_ENABLED          = var.idp_oidc_enabled

      # Email
      DEFAULT_FROM_EMAIL           = var.auto_email
      SERVICE_ACCOUNT_EMAIL_DOMAIN = var.service_account_email_domain

      # Logging
      LOG_FORMAT = var.log_format
    },
    # Memorystore only exists when Celery is enabled. Without CACHE_URL, HydroServer caches in the database.
    local.celery_enabled ? {
      CACHE_URL         = "redis://${local.redis_address}/0"
      CELERY_BROKER_URL = "redis://${local.redis_address}/1"
    } : {},
  )

  # Secret Manager secrets passed to every HydroServer container.
  hydroserver_common_secret_env = {
    DATABASE_URL         = google_secret_manager_secret.hydroserver_database_url.id
    SMTP_URL             = google_secret_manager_secret.hydroserver_smtp_url.id
    SECRET_KEY           = google_secret_manager_secret.hydroserver_secret_key.id
    IDP_OIDC_PRIVATE_KEY = google_secret_manager_secret.hydroserver_idp_oidc_private_key.id
  }

  # The Serverless VPC connector is only needed to reach Memorystore. Cloud SQL is reached through the
  # Cloud SQL Auth Proxy volume.
  vpc_connector_ids = local.celery_enabled ? [google_vpc_access_connector.hydroserver_serverless_connector[0].id] : []
}


# ---------------------------------
# GCP Cloud Run Web Service
# ---------------------------------

resource "google_cloud_run_v2_service" "hydroserver_web_service" {
  name                = "hs-web-${var.environment}"
  location            = var.gcp_region
  deletion_protection = var.prevent_service_deletion
  ingress             = "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"

  scaling {
    scaling_mode = "AUTOMATIC"
  }

  template {
    labels = {
      restart-token = var.cloud_run_restart_token
    }

    max_instance_request_concurrency = var.gunicorn_workers * var.gunicorn_threads

    containers {
      image   = local.hydroserver_image
      command = ["sh", "-c"]
      args    = ["gunicorn --bind 0.0.0.0:8000 --workers ${var.gunicorn_workers} --threads ${var.gunicorn_threads} hydroserver.wsgi:application"]

      resources {
        limits = {
          cpu    = var.cloud_run_web_cpu
          memory = var.cloud_run_web_memory
        }
        startup_cpu_boost = true
      }

      ports {
        container_port = 8000
      }

      volume_mounts {
        name       = "cloudsql"
        mount_path = "/cloudsql"
      }

      dynamic "env" {
        for_each = local.hydroserver_common_secret_env
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = env.value
              version = "latest"
            }
          }
        }
      }

      dynamic "env" {
        for_each = local.hydroserver_common_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }

    service_account = google_service_account.hydroserver_cloud_run_service_account.email

    volumes {
      name = "cloudsql"
      cloud_sql_instance {
        instances = [google_sql_database_instance.hydroserver_postgresql.connection_name]
      }
    }

    scaling {
      min_instance_count = var.cloud_run_scaling_min_instance
      max_instance_count = var.cloud_run_scaling_max_instance
    }

    dynamic "vpc_access" {
      for_each = local.vpc_connector_ids
      content {
        connector = vpc_access.value
        egress    = "PRIVATE_RANGES_ONLY"
      }
    }
  }

  depends_on = [
    google_sql_database_instance.hydroserver_postgresql,
    null_resource.ghcr_to_artifact_registry,
    google_secret_manager_secret_version.hydroserver_database_url_value,
    google_secret_manager_secret_version.hydroserver_secret_key_value,
    google_secret_manager_secret_iam_member.hydroserver_secret_access,
  ]
}

resource "google_cloud_run_service_iam_member" "hydroserver_web_service_public_access" {
  count    = var.public_access_enabled ? 1 : 0
  location = google_cloud_run_v2_service.hydroserver_web_service.location
  service  = google_cloud_run_v2_service.hydroserver_web_service.name
  role     = "roles/run.invoker"
  member   = "allUsers"
}


# ---------------------------------
# GCP Cloud Run Celery Worker
# ---------------------------------

resource "google_cloud_run_v2_worker_pool" "hydroserver_worker" {
  count               = local.celery_enabled ? 1 : 0
  name                = "hs-worker-${var.environment}"
  location            = var.gcp_region
  deletion_protection = var.prevent_service_deletion

  scaling {
    scaling_mode          = "MANUAL"
    manual_instance_count = var.cloud_run_worker_instance_count
  }

  template {
    labels = {
      restart-token = var.cloud_run_restart_token
    }

    containers {
      image   = local.hydroserver_image
      command = ["celery"]
      args    = ["-A", "hydroserver", "worker", "--loglevel=INFO", "--concurrency=${var.celery_worker_concurrency}"]

      resources {
        limits = {
          cpu    = var.cloud_run_worker_cpu
          memory = var.cloud_run_worker_memory
        }
      }

      volume_mounts {
        name       = "cloudsql"
        mount_path = "/cloudsql"
      }

      dynamic "env" {
        for_each = local.hydroserver_common_secret_env
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = env.value
              version = "latest"
            }
          }
        }
      }

      dynamic "env" {
        for_each = local.hydroserver_common_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }

    service_account = google_service_account.hydroserver_cloud_run_service_account.email

    volumes {
      name = "cloudsql"
      cloud_sql_instance {
        instances = [google_sql_database_instance.hydroserver_postgresql.connection_name]
      }
    }

    vpc_access {
      connector = google_vpc_access_connector.hydroserver_serverless_connector[0].id
      egress    = "PRIVATE_RANGES_ONLY"
    }
  }

  depends_on = [
    google_sql_database_instance.hydroserver_postgresql,
    null_resource.ghcr_to_artifact_registry,
    google_secret_manager_secret_version.hydroserver_database_url_value,
    google_secret_manager_secret_version.hydroserver_secret_key_value,
    google_secret_manager_secret_iam_member.hydroserver_secret_access,
  ]
}


# ---------------------------------
# GCP Cloud Run Celery Scheduler
# ---------------------------------

resource "google_cloud_run_v2_worker_pool" "hydroserver_scheduler" {
  count               = local.celery_enabled ? 1 : 0
  name                = "hs-scheduler-${var.environment}"
  location            = var.gcp_region
  deletion_protection = var.prevent_service_deletion

  scaling {
    scaling_mode          = "MANUAL"
    manual_instance_count = 1
  }

  template {
    labels = {
      restart-token = var.cloud_run_restart_token
    }

    containers {
      image   = local.hydroserver_image
      command = ["celery"]
      args    = ["-A", "hydroserver", "beat", "--loglevel=INFO"]

      resources {
        limits = {
          cpu    = var.cloud_run_scheduler_cpu
          memory = var.cloud_run_scheduler_memory
        }
      }

      volume_mounts {
        name       = "cloudsql"
        mount_path = "/cloudsql"
      }

      dynamic "env" {
        for_each = local.hydroserver_common_secret_env
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = env.value
              version = "latest"
            }
          }
        }
      }

      dynamic "env" {
        for_each = local.hydroserver_common_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }

    service_account = google_service_account.hydroserver_cloud_run_service_account.email

    volumes {
      name = "cloudsql"
      cloud_sql_instance {
        instances = [google_sql_database_instance.hydroserver_postgresql.connection_name]
      }
    }

    vpc_access {
      connector = google_vpc_access_connector.hydroserver_serverless_connector[0].id
      egress    = "PRIVATE_RANGES_ONLY"
    }
  }

  depends_on = [
    google_sql_database_instance.hydroserver_postgresql,
    null_resource.ghcr_to_artifact_registry,
    google_secret_manager_secret_version.hydroserver_database_url_value,
    google_secret_manager_secret_version.hydroserver_secret_key_value,
    google_secret_manager_secret_iam_member.hydroserver_secret_access,
  ]
}


# ---------------------------------
# GCP Cloud Run Initialize Job
# ---------------------------------

resource "google_cloud_run_v2_job" "hydroserver_init_service" {
  name                = "hs-init-${var.environment}"
  location            = var.gcp_region
  deletion_protection = var.prevent_service_deletion

  template {
    template {
      containers {
        image   = local.hydroserver_image
        command = ["/bin/sh", "-c"]
        args    = ["python manage.py check"]

        resources {
          limits = {
            cpu    = var.cloud_run_init_cpu
            memory = var.cloud_run_init_memory
          }
        }

        volume_mounts {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }

        dynamic "env" {
          for_each = local.hydroserver_common_secret_env
          content {
            name = env.key
            value_source {
              secret_key_ref {
                secret  = env.value
                version = "latest"
              }
            }
          }
        }

        dynamic "env" {
          for_each = local.hydroserver_common_env
          content {
            name  = env.key
            value = env.value
          }
        }
      }

      service_account = google_service_account.hydroserver_cloud_run_service_account.email
      max_retries     = 0

      volumes {
        name = "cloudsql"
        cloud_sql_instance {
          instances = [google_sql_database_instance.hydroserver_postgresql.connection_name]
        }
      }

      dynamic "vpc_access" {
        for_each = local.vpc_connector_ids
        content {
          connector = vpc_access.value
          egress    = "PRIVATE_RANGES_ONLY"
        }
      }
    }
  }

  depends_on = [
    google_sql_database_instance.hydroserver_postgresql,
    null_resource.ghcr_to_artifact_registry,
    google_secret_manager_secret_version.hydroserver_database_url_value,
    google_secret_manager_secret_version.hydroserver_secret_key_value,
    google_secret_manager_secret_iam_member.hydroserver_secret_access,
  ]
}


# ---------------------------------
# GCP Cloud Run Service Account
# ---------------------------------

resource "google_service_account" "hydroserver_cloud_run_service_account" {
  account_id   = "hs-cloud-run-${var.environment}"
  display_name = "HydroServer Cloud Run Service Account - ${var.environment}"
  project      = data.google_project.current.project_id
}

resource "google_project_iam_member" "hydroserver_cloud_run_sql_access" {
  project = data.google_project.current.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.hydroserver_cloud_run_service_account.email}"
}

resource "google_storage_bucket_iam_member" "hydroserver_cloud_run_bucket_access" {
  for_each = {
    static = google_storage_bucket.hydroserver_static_bucket.name
    media  = google_storage_bucket.hydroserver_media_bucket.name
  }
  bucket = each.value
  role   = "roles/storage.admin"
  member = "serviceAccount:${google_service_account.hydroserver_cloud_run_service_account.email}"
}

resource "google_secret_manager_secret_iam_member" "hydroserver_secret_access" {
  for_each  = local.hydroserver_common_secret_env
  project   = data.google_project.current.project_id
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.hydroserver_cloud_run_service_account.email}"
}

resource "google_project_iam_member" "hydroserver_cloud_run_invoker" {
  project = data.google_project.current.project_id
  role    = "roles/run.invoker"
  member  = "serviceAccount:${google_service_account.hydroserver_cloud_run_service_account.email}"
}

resource "google_project_iam_member" "hydroserver_cloud_run_vpc_access" {
  project = data.google_project.current.project_id
  role    = "roles/compute.networkUser"
  member  = "serviceAccount:${google_service_account.hydroserver_cloud_run_service_account.email}"
}


# ---------------------------------
# GCP Serverless VPC Connector
# ---------------------------------

resource "google_vpc_access_connector" "hydroserver_serverless_connector" {
  count         = local.celery_enabled ? 1 : 0
  name          = "hs-${var.environment}-connector"
  region        = var.gcp_region
  network       = "default"
  min_instances = 2
  max_instances = 5
  ip_cidr_range = var.vpc_connector_ip_range
}


# ---------------------------------
# GCP Cloud Run Service Secrets
# ---------------------------------

resource "google_secret_manager_secret" "hydroserver_smtp_url" {
  secret_id = "hs-${var.environment}-smtp-url"
  replication {
    user_managed {
      replicas {
        location = var.gcp_region
      }
    }
  }
}

resource "google_secret_manager_secret_version" "hydroserver_smtp_url_version" {
  secret      = google_secret_manager_secret.hydroserver_smtp_url.id
  secret_data = var.smtp_url != "" ? var.smtp_url : "smtp://127.0.0.1:1025"
}
