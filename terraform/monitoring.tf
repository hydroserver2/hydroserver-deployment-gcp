# ---------------------------------
# GCP Cloud Monitoring - Shared Locals
# ---------------------------------

locals {
  notification_email_list    = [for e in split(",", var.notification_emails) : trimspace(e) if trimspace(e) != ""]
  notification_channel_names = [for ch in google_monitoring_notification_channel.email : ch.name]
  uptime_host                = replace(replace(var.proxy_base_url, "https://", ""), "http://", "")
  database_id                = "${var.gcp_project_id}:${google_sql_database_instance.hydroserver_postgresql.name}"

  # The worker and scheduler only exist when Celery is enabled.
  monitored_cloud_run_services = merge(
    {
      web = {
        resource_type = "cloud_run_revision"
        name_label    = "service_name"
        name          = google_cloud_run_v2_service.hydroserver_web_service.name
      }
    },
    local.celery_enabled ? {
      worker = {
        resource_type = "cloud_run_worker_pool"
        name_label    = "worker_pool_name"
        name          = "hs-worker-${var.environment}"
      }
      scheduler = {
        resource_type = "cloud_run_worker_pool"
        name_label    = "worker_pool_name"
        name          = "hs-scheduler-${var.environment}"
      }
    } : {},
  )

  cloud_sql_utilization_metrics = {
    cpu = {
      metric    = "cloudsql.googleapis.com/database/cpu/utilization"
      threshold = var.alert_cpu_utilization_threshold
    }
    memory = {
      metric    = "cloudsql.googleapis.com/database/memory/utilization"
      threshold = var.alert_memory_utilization_threshold
    }
    disk = {
      metric    = "cloudsql.googleapis.com/database/disk/utilization"
      threshold = var.alert_disk_utilization_threshold
    }
  }
}


# ---------------------------------
# GCP Cloud Monitoring - Notification Channels
# ---------------------------------

resource "google_monitoring_notification_channel" "email" {
  for_each     = toset(local.notification_email_list)
  display_name = "HydroServer ${var.environment} - ${each.value}"
  type         = "email"

  labels = {
    email_address = each.value
  }
}


# ---------------------------------
# GCP Cloud Monitoring - Uptime Monitoring
# ---------------------------------

resource "google_monitoring_uptime_check_config" "hydroserver_web_uptime" {
  display_name = "hs-${var.environment}-web-uptime"
  timeout      = "10s"
  period       = "60s"

  http_check {
    path         = "/"
    port         = 443
    use_ssl      = true
    validate_ssl = true
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.gcp_project_id
      host       = local.uptime_host
    }
  }
}

resource "google_monitoring_alert_policy" "hydroserver_web_uptime_alert" {
  display_name = "hs-${var.environment}-web-uptime-alert"
  combiner     = "OR"

  conditions {
    display_name = "Uptime check failed"
    condition_threshold {
      filter          = "resource.type=\"uptime_url\" AND metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.hydroserver_web_uptime.uptime_check_id}\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      duration        = "0s"

      aggregations {
        alignment_period     = "1200s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.host", "resource.label.project_id"]
      }

      trigger {
        count = 1
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "The HydroServer web/API service for the ${var.environment} environment is failing uptime checks."
    mime_type = "text/markdown"
  }
}


# ---------------------------------
# GCP Cloud Monitoring - API Monitoring
# ---------------------------------

resource "google_monitoring_alert_policy" "hydroserver_web_5xx_alert" {
  display_name = "hs-${var.environment}-web-5xx-rate"
  combiner     = "OR"

  conditions {
    display_name = "5xx error rate"
    condition_threshold {
      filter          = "resource.type=\"cloud_run_revision\" AND resource.label.service_name=\"${google_cloud_run_v2_service.hydroserver_web_service.name}\" AND metric.type=\"run.googleapis.com/request_count\" AND metric.label.response_code_class=\"5xx\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.alert_5xx_threshold
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_RATE"
        cross_series_reducer = "REDUCE_SUM"
        group_by_fields      = ["resource.label.service_name"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer web service (${var.environment}) is returning a sustained elevated rate of HTTP 5xx responses."
    mime_type = "text/markdown"
  }
}

resource "google_monitoring_alert_policy" "hydroserver_web_4xx_alert" {
  display_name = "hs-${var.environment}-web-4xx-rate"
  combiner     = "OR"

  conditions {
    display_name = "4xx error rate"
    condition_threshold {
      filter          = "resource.type=\"cloud_run_revision\" AND resource.label.service_name=\"${google_cloud_run_v2_service.hydroserver_web_service.name}\" AND metric.type=\"run.googleapis.com/request_count\" AND metric.label.response_code_class=\"4xx\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.alert_4xx_threshold
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_RATE"
        cross_series_reducer = "REDUCE_SUM"
        group_by_fields      = ["resource.label.service_name"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer web service (${var.environment}) is returning a sustained elevated rate of HTTP 4xx responses."
    mime_type = "text/markdown"
  }
}

resource "google_monitoring_alert_policy" "hydroserver_web_latency_alert" {
  display_name = "hs-${var.environment}-web-latency"
  combiner     = "OR"

  conditions {
    display_name = "p99 request latency"
    condition_threshold {
      filter          = "resource.type=\"cloud_run_revision\" AND resource.label.service_name=\"${google_cloud_run_v2_service.hydroserver_web_service.name}\" AND metric.type=\"run.googleapis.com/request_latencies\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.alert_latency_threshold_ms
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_PERCENTILE_99"
        cross_series_reducer = "REDUCE_MEAN"
        group_by_fields      = ["resource.label.service_name"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer web service (${var.environment}) p99 request latency has been sustained above ${var.alert_latency_threshold_ms}ms."
    mime_type = "text/markdown"
  }
}

resource "google_monitoring_alert_policy" "hydroserver_cloud_run_cpu_alert" {
  for_each     = local.monitored_cloud_run_services
  display_name = "hs-${var.environment}-${each.key}-cpu-utilization"
  combiner     = "OR"

  conditions {
    display_name = "CPU utilization"
    condition_threshold {
      filter          = "resource.type=\"${each.value.resource_type}\" AND resource.label.${each.value.name_label}=\"${each.value.name}\" AND metric.type=\"run.googleapis.com/container/cpu/utilizations\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.alert_cpu_utilization_threshold
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_PERCENTILE_99"
        cross_series_reducer = "REDUCE_MEAN"
        group_by_fields      = ["resource.label.${each.value.name_label}"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer ${each.key} service (${var.environment}) CPU utilization has been sustained above the configured threshold."
    mime_type = "text/markdown"
  }
}

resource "google_monitoring_alert_policy" "hydroserver_cloud_run_memory_alert" {
  for_each     = local.monitored_cloud_run_services
  display_name = "hs-${var.environment}-${each.key}-memory-utilization"
  combiner     = "OR"

  conditions {
    display_name = "Memory utilization"
    condition_threshold {
      filter          = "resource.type=\"${each.value.resource_type}\" AND resource.label.${each.value.name_label}=\"${each.value.name}\" AND metric.type=\"run.googleapis.com/container/memory/utilizations\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.alert_memory_utilization_threshold
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_PERCENTILE_99"
        cross_series_reducer = "REDUCE_MEAN"
        group_by_fields      = ["resource.label.${each.value.name_label}"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer ${each.key} service (${var.environment}) memory utilization has been sustained above the configured threshold."
    mime_type = "text/markdown"
  }
}


# ---------------------------------
# GCP Cloud Monitoring - Database Monitoring
# ---------------------------------

resource "google_monitoring_alert_policy" "hydroserver_database_utilization_alert" {
  for_each     = local.cloud_sql_utilization_metrics
  display_name = "hs-${var.environment}-database-${each.key}-utilization"
  combiner     = "OR"

  conditions {
    display_name = "${each.key} utilization"
    condition_threshold {
      filter          = "resource.type=\"cloudsql_database\" AND resource.label.database_id=\"${local.database_id}\" AND metric.type=\"${each.value.metric}\""
      comparison      = "COMPARISON_GT"
      threshold_value = each.value.threshold
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_MEAN"
        cross_series_reducer = "REDUCE_MEAN"
        group_by_fields      = ["resource.label.database_id"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer database (${var.environment}) ${each.key} utilization has been sustained above the configured threshold."
    mime_type = "text/markdown"
  }
}

resource "google_monitoring_alert_policy" "hydroserver_database_unavailable_alert" {
  display_name = "hs-${var.environment}-database-unavailable"
  combiner     = "OR"

  conditions {
    display_name = "Instance not RUNNABLE"
    condition_threshold {
      filter          = "resource.type=\"cloudsql_database\" AND resource.label.database_id=\"${local.database_id}\" AND metric.type=\"cloudsql.googleapis.com/database/instance_state\" AND metric.label.state=\"RUNNABLE\""
      comparison      = "COMPARISON_LT"
      threshold_value = 1
      duration        = "300s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_FRACTION_TRUE"
        cross_series_reducer = "REDUCE_MEAN"
        group_by_fields      = ["resource.label.database_id"]
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "HydroServer database instance (${var.environment}) has not been in a RUNNABLE state for over 5 minutes."
    mime_type = "text/markdown"
  }
}

# NOTE: Cloud SQL does not export a dedicated backup-status metric, so backup failures are
# detected via a log-based metric over Cloud SQL's operation logs instead. Validate this filter
# against real log entries after the first apply - Cloud SQL's log format for backup outcomes
# isn't precisely documented in the metrics reference.
resource "google_logging_metric" "hydroserver_database_backup_failure" {
  name   = "hs-${var.environment}-database-backup-failure"
  filter = "resource.type=\"cloudsql_database\" AND resource.labels.database_id=\"${local.database_id}\" AND protoPayload.methodName=\"cloudsql.instances.backup\" AND severity>=ERROR"

  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    unit        = "1"
  }
}

resource "google_monitoring_alert_policy" "hydroserver_database_backup_failure_alert" {
  display_name = "hs-${var.environment}-database-backup-failure"
  combiner     = "OR"

  conditions {
    display_name = "Backup failure logged"
    condition_threshold {
      filter          = "resource.type=\"cloudsql_database\" AND metric.type=\"logging.googleapis.com/user/${google_logging_metric.hydroserver_database_backup_failure.name}\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"

      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_COUNT"
      }
    }
  }

  notification_channels = local.notification_channel_names

  documentation {
    content   = "A Cloud SQL backup failure was logged for the HydroServer database (${var.environment})."
    mime_type = "text/markdown"
  }
}