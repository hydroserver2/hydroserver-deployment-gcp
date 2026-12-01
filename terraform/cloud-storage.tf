# ---------------------------------
# Static Bucket
# ---------------------------------

resource "google_storage_bucket" "hydroserver_static_bucket" {
  name                        = "hs-static-${var.environment}-${var.gcp_project_id}"
  location                    = var.gcp_region
  project                     = var.gcp_project_id
  force_destroy               = !var.prevent_service_deletion
  uniform_bucket_level_access = false
}

resource "google_storage_bucket_iam_member" "hydroserver_static_bucket_public_access" {
  count  = var.public_access_enabled ? 1 : 0
  bucket = google_storage_bucket.hydroserver_static_bucket.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"
}


# ---------------------------------
# Sign-In Provider Icons
# ---------------------------------

locals {
  provider_icons_dir     = "${path.module}/../provider-icons"
  bundled_provider_icons = ["github.png", "google.png", "microsoft.png", "orcid.png"]
}

resource "google_storage_bucket_object" "hydroserver_provider_icons" {
  for_each      = fileset(local.provider_icons_dir, "*.png")
  name          = "static/provider-icons/${each.value}"
  bucket        = google_storage_bucket.hydroserver_static_bucket.name
  source        = "${local.provider_icons_dir}/${each.value}"
  content_type  = "image/png"
  cache_control = "public, max-age=300"

  lifecycle {
    precondition {
      condition     = !contains(local.bundled_provider_icons, each.value)
      error_message = "${each.value} is bundled with HydroServer and would be overwritten by collectstatic. Use a different file name and set \"icon\" in the provider's settings."
    }
  }
}


# ---------------------------------
# Media Bucket
# ---------------------------------

resource "google_storage_bucket" "hydroserver_media_bucket" {
  name                        = "hs-media-${var.environment}-${var.gcp_project_id}"
  location                    = var.gcp_region
  project                     = var.gcp_project_id
  force_destroy               = !var.prevent_data_deletion
  uniform_bucket_level_access = false
}

resource "google_storage_bucket_iam_member" "hydroserver_media_bucket_public_access" {
  count  = var.public_access_enabled ? 1 : 0
  bucket = google_storage_bucket.hydroserver_media_bucket.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"
}
