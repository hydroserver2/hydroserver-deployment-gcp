terraform {
  required_version = "~> 1.16"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.3"
    }
  }
  backend "gcs" {}
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region

  default_labels = {
    "project"                 = var.gcp_project_label
    "hydroserver-environment" = var.environment
    "hydroserver-managed-by"  = "terraform"
  }
}

data "google_project" "current" {
  project_id = var.gcp_project_id
}

data "google_client_config" "current" {}


# ---------------------------------
# GCP Environment Configuration
# ---------------------------------

variable "environment" {
  description = "The name of the HydroServer environment (prod, stage, dev)"
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,11}$", var.environment))
    error_message = "The GitHub environment name must start with a lowercase letter and contain only lowercase letters, digits, and dashes (12 characters at most), because it's used in GCP resource names with length limits."
  }
}

variable "gcp_project_id" {
  description = "The project ID for this HydroServer instance."
  type        = string
}

variable "gcp_region" {
  description = "The GCP region this HydroServer instance will be deployed in."
  type        = string
}

variable "hydroserver_version" {
  description = "The HydroServer release tag to deploy (e.g. v2.0.0)."
  type        = string

  validation {
    condition     = trimspace(var.hydroserver_version) != "" && lower(var.hydroserver_version) != "latest"
    error_message = "Set HYDROSERVER_VERSION to a specific HydroServer release tag, such as v2.0.0. 'latest' isn't allowed."
  }
}

variable "prevent_data_deletion" {
  description = "Controls whether the Cloud SQL database and media bucket will be protected from deletion."
  type        = bool
  default     = true
}

variable "prevent_service_deletion" {
  description = "Controls whether the Cloud Run services, worker pools, and job, and a static bucket with files in it, will be protected from deletion."
  type        = bool
  default     = true
}

variable "public_access_enabled" {
  description = "Controls whether the Cloud Run web service and the static and media buckets are publicly readable."
  type        = bool
  default     = false
}

variable "gcp_project_label" {
  description = "Value of the project label applied to every GCP resource that supports labels."
  type        = string
  default     = "hydroserver"

  validation {
    condition     = can(regex("^[a-z0-9_-]{1,63}$", var.gcp_project_label))
    error_message = "GCP_PROJECT_LABEL must be 1-63 characters of lowercase letters, digits, dashes, or underscores."
  }
}


# ---------------------------------
# GCP Cloud SQL Configuration
# ---------------------------------

variable "cloud_sql_database_version" {
  description = "The PostgreSQL version deployed by Cloud SQL."
  type        = string
  default     = "POSTGRES_17"
}

variable "cloud_sql_tier" {
  description = "The database tier used by Cloud SQL."
  type        = string
  default     = "db-f1-micro"
}

variable "cloud_sql_edition" {
  description = "The database edition used by Cloud SQL."
  type        = string
  default     = "ENTERPRISE"
}

variable "cloud_sql_disk_size" {
  description = "The size of Cloud SQL's database disk, in gigabytes."
  type        = number
  default     = 10

  validation {
    condition     = var.cloud_sql_disk_size >= 10 && floor(var.cloud_sql_disk_size) == var.cloud_sql_disk_size
    error_message = "CLOUD_SQL_DISK_SIZE must be a whole number of at least 10."
  }
}

variable "cloud_sql_backup_enabled" {
  description = "Controls whether Cloud SQL will create automated database backups."
  type        = bool
  default     = true
}

variable "cloud_sql_backup_count" {
  description = "The number of backups (days) Cloud SQL will retain backups."
  type        = number
  default     = 14
}

# ---------------------------------
# GCP Cloud Run Configuration
# ---------------------------------

variable "proxy_base_url" {
  description = "The base URL HydroServer will be served from."
  type        = string
}

variable "smtp_url" {
  description = "The SMTP URL HydroServer will use."
  type        = string
  default     = "smtp://127.0.0.1:1025"
  sensitive   = true
}

variable "api_rate_limits" {
  description = "HydroServer's API rate limits, as a JSON object with \"anonymous\" and/or \"authenticated\" rates (e.g. \"300/m\"). Set to false to disable."
  type        = string
  default     = "{\"anonymous\": \"300/m\", \"authenticated\": \"1000/m\"}"

  validation {
    condition     = can(keys(jsondecode(var.api_rate_limits))) || try(jsondecode(var.api_rate_limits) == false, false)
    error_message = "API_RATE_LIMITS must be a JSON object (e.g. {\"anonymous\": \"300/m\"}) or false (lowercase)."
  }
}

variable "account_rate_limits" {
  description = "HydroServer's account rate limits, as a JSON object of django-allauth ACCOUNT_RATE_LIMITS overrides. {} uses allauth's defaults; false disables them."
  type        = string
  default     = "{}"

  validation {
    condition     = can(keys(jsondecode(var.account_rate_limits))) || try(jsondecode(var.account_rate_limits) == false, false)
    error_message = "ACCOUNT_RATE_LIMITS must be a JSON object (e.g. {} or {\"login_failed\": \"5/m/ip\"}) or false (lowercase)."
  }
}

variable "gunicorn_workers" {
  description = "The number of gunicorn workers to spawn per web service container."
  type        = number
  default     = 3

  validation {
    condition     = var.gunicorn_workers >= 1 && floor(var.gunicorn_workers) == var.gunicorn_workers
    error_message = "GUNICORN_WORKERS must be a whole number of at least 1."
  }
}

variable "gunicorn_threads" {
  description = "The number of threads each gunicorn worker uses to handle requests."
  type        = number
  default     = 4

  validation {
    condition     = var.gunicorn_threads >= 1 && floor(var.gunicorn_threads) == var.gunicorn_threads
    error_message = "GUNICORN_THREADS must be a whole number of at least 1."
  }
}

variable "debug_enabled" {
  description = "Enables debug mode in Django. Should be disabled in production."
  type        = string
  default     = "False"
}

variable "auto_email" {
  description = "The email address account management emails will be sent from."
  type        = string
  default     = "no-reply@127.0.0.1:1025"
}

variable "account_signup_enabled" {
  description = "Allows new users to create HydroServer accounts."
  type        = string
  default     = "True"
}

variable "account_ownership_enabled" {
  description = "Allows new users to create and own workspaces."
  type        = string
  default     = "True"
}

variable "socialaccount_signup_only" {
  description = "Only allows new accounts to be created through third-party identity providers (e.g. Google)."
  type        = string
  default     = "False"
}

variable "csrf_trusted_origins" {
  description = "Allows trusted origins to authenticate with HydroServer's APIs."
  type        = string
  default     = ""
}

variable "allowed_hosts" {
  description = "A comma-separated list of host/domain names HydroServer is allowed to serve."
  type        = string
  default     = ""
}

variable "noindex_enabled" {
  description = "Tells search engines not to index HydroServer when set to True."
  type        = string
  default     = "False"
}

variable "session_cookie_name" {
  description = "The name of HydroServer's session cookie."
  type        = string
  default     = "hs_session"
}

variable "service_account_email_domain" {
  description = "The email domain used for HydroServer's auto-generated service account emails."
  type        = string
  default     = "hydroserver.local"
}

variable "log_format" {
  description = "The format HydroServer emits application logs in."
  type        = string
  default     = "json"
}

variable "idp_oidc_enabled" {
  description = "Enables HydroServer OIDC identity provider feature."
  type        = string
  default     = "False"
}

variable "media_storage_enabled" {
  description = "Enables media file storage in HydroServer."
  type        = string
  default     = "True"
}

variable "cloud_run_web_cpu" {
  description = "The number of vCPUs to assign to each web service container."
  type        = string
  default     = "1"
}

variable "cloud_run_web_memory" {
  description = "The amount of memory to assign to each web service container."
  type        = string
  default     = "2Gi"
}

variable "celery_enabled" {
  description = "Runs a Celery worker, Celery scheduler and Memorystore for Redis. When disabled, HydroServer's web service runs background tasks itself and caches in the database."
  type        = string
  default     = "True"

  validation {
    condition     = contains(["true", "false"], lower(var.celery_enabled))
    error_message = "CELERY_ENABLED must be True or False."
  }
}

variable "cloud_run_worker_cpu" {
  description = "The number of vCPUs to assign to each worker service container."
  type        = string
  default     = "1"
}

variable "cloud_run_worker_memory" {
  description = "The amount of memory to assign to each worker service container."
  type        = string
  default     = "2Gi"
}

variable "cloud_run_worker_instance_count" {
  description = "The number of Celery worker containers Cloud Run will run."
  type        = number
  default     = 1

  validation {
    condition     = var.cloud_run_worker_instance_count >= 1 && floor(var.cloud_run_worker_instance_count) == var.cloud_run_worker_instance_count
    error_message = "CLOUD_RUN_WORKER_INSTANCE_COUNT must be a whole number of at least 1."
  }
}

variable "celery_worker_concurrency" {
  description = "The number of tasks each Celery worker container runs at once."
  type        = number
  default     = 2

  validation {
    condition     = var.celery_worker_concurrency >= 1 && floor(var.celery_worker_concurrency) == var.celery_worker_concurrency
    error_message = "CELERY_WORKER_CONCURRENCY must be a whole number of at least 1."
  }
}

variable "cloud_run_scheduler_cpu" {
  description = "The number of vCPUs to assign to each scheduler service container."
  type        = string
  default     = "1"
}

variable "cloud_run_scheduler_memory" {
  description = "The amount of memory to assign to each scheduler service container."
  type        = string
  default     = "2Gi"
}

variable "cloud_run_init_cpu" {
  description = "The number of vCPUs to assign to the initialization management container."
  type        = string
  default     = "1"
}

variable "cloud_run_init_memory" {
  description = "The amount of memory to assign to the initialization management container."
  type        = string
  default     = "2Gi"
}

variable "cloud_run_scaling_min_instance" {
  description = "The minimum number of web service containers Cloud Run will run."
  type        = number
  default     = 1
}

variable "cloud_run_scaling_max_instance" {
  description = "The maximum number of web service containers Cloud Run will run."
  type        = number
  default     = 1
}

variable "cloud_run_restart_token" {
  description = "Changing this value forces new revisions of the web, worker, and scheduler services. Set by the apply workflow."
  type        = string
  default     = "initial"

  validation {
    condition     = can(regex("^[a-z0-9_-]{1,63}$", var.cloud_run_restart_token))
    error_message = "cloud_run_restart_token must be 1-63 characters of lowercase letters, digits, dashes, or underscores."
  }
}

output "cloud_run_restart_token" {
  value = var.cloud_run_restart_token
}

variable "vpc_connector_ip_range" {
  description = "An unused /28 range in the project's default VPC network for this environment's Serverless VPC connector. Must be unique for each environment in the project."
  type        = string
  default     = "10.8.0.0/28"

  validation {
    condition     = can(cidrhost(var.vpc_connector_ip_range, 0)) && endswith(var.vpc_connector_ip_range, "/28")
    error_message = "VPC_CONNECTOR_IP_RANGE must be a /28 CIDR range, such as 10.8.0.0/28."
  }
}

variable "redis_tier" {
  description = "The tier of Redis to use."
  type        = string
  default     = "BASIC"
}

variable "redis_version" {
  description = "The version of Redis to use."
  type        = string
  default     = "REDIS_7_0"
}

variable "redis_memory" {
  description = "The amount of memory to assign to Redis in GB."
  type        = number
  default     = 1
}


# ---------------------------------
# GCP Cloud Monitoring Configuration
# ---------------------------------

variable "notification_emails" {
  description = "Comma-separated list of email addresses that will receive Cloud Monitoring alert notifications."
  type        = string
  default     = ""
}

variable "alert_5xx_threshold" {
  description = "The rate (requests/second, sustained over 5 minutes) of HTTP 5xx responses from the web service that will trigger an alert."
  type        = number
  default     = 1
}

variable "alert_4xx_threshold" {
  description = "The rate (requests/second, sustained over 5 minutes) of HTTP 4xx responses from the web service that will trigger an alert."
  type        = number
  default     = 20
}

variable "alert_latency_threshold_ms" {
  description = "The p99 request latency (in milliseconds) that will trigger an alert."
  type        = number
  default     = 3000
}

variable "alert_cpu_utilization_threshold" {
  description = "The CPU utilization (as a fraction of 1.0) that will trigger an alert for Cloud Run and Cloud SQL."
  type        = number
  default     = 0.8
}

variable "alert_memory_utilization_threshold" {
  description = "The memory utilization (as a fraction of 1.0) that will trigger an alert for Cloud Run and Cloud SQL."
  type        = number
  default     = 0.8
}

variable "alert_disk_utilization_threshold" {
  description = "The disk utilization (as a fraction of 1.0) that will trigger an alert for Cloud SQL."
  type        = number
  default     = 0.8
}


# ---------------------------------
# GCP Load Balancer Configuration
# ---------------------------------

variable "web_service_timeout" {
  description = "The time (in seconds) the load balancer waits for a response from the web service."
  type        = number
  default     = 30
}

variable "gcp_ssl_certificate_name" {
  description = "The name of the GCP SSL certificate HydroServer will use."
  type        = string
}


# ---------------------------------
# GCP Cloud Armor Configuration
# ---------------------------------

variable "cloud_armor_rate_limit" {
  description = "The number of requests per minute a single client IP can send to the web service before Cloud Armor returns 429."
  type        = number
  default     = 1000

  validation {
    condition     = var.cloud_armor_rate_limit >= 1 && floor(var.cloud_armor_rate_limit) == var.cloud_armor_rate_limit
    error_message = "CLOUD_ARMOR_RATE_LIMIT must be a whole number of at least 1."
  }
}

variable "cloud_armor_auth_rate_limit" {
  description = "The number of account POST requests per minute a single client IP can send before Cloud Armor returns 429."
  type        = number
  default     = 30

  validation {
    condition     = var.cloud_armor_auth_rate_limit >= 1 && floor(var.cloud_armor_auth_rate_limit) == var.cloud_armor_auth_rate_limit
    error_message = "CLOUD_ARMOR_AUTH_RATE_LIMIT must be a whole number of at least 1."
  }
}

variable "cloud_armor_throttle_enabled" {
  description = "Throttles clients over Cloud Armor's general rate limit. When false, Cloud Armor only logs the requests it would throttle."
  type        = bool
  default     = true
}

variable "cloud_armor_auth_throttle_enabled" {
  description = "Throttles clients over Cloud Armor's account endpoint rate limit. When false, Cloud Armor only logs the requests it would throttle."
  type        = bool
  default     = true
}

variable "cloud_armor_waf_enabled" {
  description = "Blocks requests that match Cloud Armor's WAF rules. When false, Cloud Armor only logs the requests it would block."
  type        = bool
  default     = true
}
