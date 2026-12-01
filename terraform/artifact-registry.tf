# ---------------------------------
# GCP Artifact Registry
# ---------------------------------

resource "google_artifact_registry_repository" "hydroserver" {
  repository_id = "hs-${var.environment}"
  provider      = google
  project       = var.gcp_project_id
  location      = var.gcp_region
  format        = "DOCKER"

  cleanup_policy_dry_run = true

  cleanup_policies {
    id     = "keep-deployed-version"
    action = "KEEP"
    condition {
      tag_state    = "TAGGED"
      tag_prefixes = [var.hydroserver_version]
    }
  }

  cleanup_policies {
    id     = "keep-recent-versions"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }

  cleanup_policies {
    id     = "delete-untagged"
    action = "DELETE"
    condition {
      tag_state  = "UNTAGGED"
      older_than = "604800s"
    }
  }

  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "7776000s"
    }
  }
}

resource "null_resource" "ghcr_to_artifact_registry" {
  depends_on = [google_artifact_registry_repository.hydroserver]

  triggers = {
    hydroserver_version = var.hydroserver_version
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = <<EOT
      set -euo pipefail

      REGION="${var.gcp_region}"
      REPO="${var.gcp_region}-docker.pkg.dev/${var.gcp_project_id}/hs-${var.environment}/hydroserver"
      HS_VERSION=${var.hydroserver_version}
      GHCR_IMAGE="ghcr.io/hydroserver2/hydroserver:${var.hydroserver_version}"

      # GCP Authentication
      gcloud auth configure-docker $REGION-docker.pkg.dev --quiet

      # Mirror HydroServer GHCR image to Artifact Registry
      docker pull --platform linux/amd64 $GHCR_IMAGE
      docker tag $GHCR_IMAGE $REPO:$HS_VERSION
      docker push $REPO:$HS_VERSION
    EOT
  }
}
