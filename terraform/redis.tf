# ---------------------------------
# GCP Memorystore for Redis
# ---------------------------------

resource "google_redis_instance" "hydroserver_redis" {
  count              = local.celery_enabled ? 1 : 0
  name               = "hs-${var.environment}"
  authorized_network = "default"

  tier           = var.redis_tier
  region         = var.gcp_region
  memory_size_gb = var.redis_memory
  redis_version  = var.redis_version
}
