# ---------------------------------
# GCP Load Balancer Backend Service
# ---------------------------------

resource "google_compute_backend_service" "hydroserver_cloudrun_backend" {
  name                  = "hs-${var.environment}-cloud-run"
  protocol              = "HTTP"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  security_policy       = google_compute_security_policy.hydroserver_security_policy.id
  timeout_sec           = var.web_service_timeout

  log_config {
    enable      = true
    sample_rate = 1.0
  }

  backend {
    group = google_compute_region_network_endpoint_group.hydroserver_neg.id
  }
}

resource "google_compute_region_network_endpoint_group" "hydroserver_neg" {
  name                  = "hs-${var.environment}-neg"
  region                = var.gcp_region
  network_endpoint_type = "SERVERLESS"

  cloud_run {
    service = google_cloud_run_v2_service.hydroserver_web_service.name
  }
}


# ---------------------------------
# GCP Load Balancer Backend Buckets (Cloud CDN)
# ---------------------------------

resource "google_compute_backend_bucket" "hydroserver_static_bucket_backend" {
  name        = "hs-${var.environment}-static"
  bucket_name = google_storage_bucket.hydroserver_static_bucket.name
  enable_cdn  = true
}

resource "google_compute_backend_bucket" "hydroserver_media_bucket_backend" {
  name        = "hs-${var.environment}-media"
  bucket_name = google_storage_bucket.hydroserver_media_bucket.name
  enable_cdn  = true
}


# ---------------------------------
# GCP URL Map
# ---------------------------------

resource "google_compute_url_map" "hydroserver_url_map" {
  name            = "hs-${var.environment}-routing"
  default_service = google_compute_backend_service.hydroserver_cloudrun_backend.self_link

  host_rule {
    hosts        = ["*"]
    path_matcher = "allpaths"
  }

  path_matcher {
    name            = "allpaths"
    default_service = google_compute_backend_service.hydroserver_cloudrun_backend.self_link

    path_rule {
      paths   = ["/static/*"]
      service = google_compute_backend_bucket.hydroserver_static_bucket_backend.self_link
    }
    path_rule {
      paths   = ["/media/*"]
      service = google_compute_backend_bucket.hydroserver_media_bucket_backend.self_link
    }
    path_rule {
      paths   = ["/*"]
      service = google_compute_backend_service.hydroserver_cloudrun_backend.self_link
    }
  }

  lifecycle {
    ignore_changes = [
      path_matcher[0].path_rule,
    ]
  }
}

data "google_compute_ssl_certificate" "hydroserver_ssl_certificate" {
  name = var.gcp_ssl_certificate_name
}

resource "google_compute_target_https_proxy" "hydroserver_https_proxy" {
  name             = "hs-${var.environment}-https-proxy"
  url_map          = google_compute_url_map.hydroserver_url_map.id
  ssl_certificates = [data.google_compute_ssl_certificate.hydroserver_ssl_certificate.id]
}

resource "google_compute_global_forwarding_rule" "hydroserver_https_forwarding_rule" {
  name                  = "hs-${var.environment}-https-forwarding"
  ip_address            = google_compute_global_address.hydroserver_ip_address.id
  target                = google_compute_target_https_proxy.hydroserver_https_proxy.id
  port_range            = "443"
  load_balancing_scheme = "EXTERNAL_MANAGED"
}


# ---------------------------------
# HTTP Redirect to HTTPS
# ---------------------------------

resource "google_compute_url_map" "hydroserver_http_redirect_url_map" {
  name = "hs-${var.environment}-http-redirect"

  default_url_redirect {
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
    https_redirect         = true
  }
}

resource "google_compute_target_http_proxy" "hydroserver_http_proxy" {
  name    = "hs-${var.environment}-http-proxy"
  url_map = google_compute_url_map.hydroserver_http_redirect_url_map.self_link
}

resource "google_compute_global_forwarding_rule" "hydroserver_http_forwarding_rule" {
  name                  = "hs-${var.environment}-http-forwarding"
  target                = google_compute_target_http_proxy.hydroserver_http_proxy.self_link
  ip_address            = google_compute_global_address.hydroserver_ip_address.address
  port_range            = "80"
  load_balancing_scheme = "EXTERNAL"
}


# ---------------------------------
# Global Static IP Address
# ---------------------------------

resource "google_compute_global_address" "hydroserver_ip_address" {
  name = "hs-${var.environment}-ip"
}


# ---------------------------------
# GCP Cloud Armor Security Policy
# ---------------------------------

resource "google_compute_security_policy" "hydroserver_security_policy" {
  name        = "hs-${var.environment}-waf-policy"
  description = "WAF policy for HydroServer - ${var.environment}"

  advanced_options_config {
    json_parsing = "STANDARD"
  }

  dynamic "rule" {
    for_each = [
      { priority = 1000, description = "Log4j and known CVE probes", waf = "cve-canary", opt_out = [] },
      { priority = 1010, description = "Vulnerability scanners", waf = "scannerdetection-v33-stable", opt_out = [] },
      { priority = 1020, description = "Path traversal", waf = "lfi-v33-stable", opt_out = [] },
      { priority = 1030, description = "HTTP protocol attacks", waf = "protocolattack-v33-stable", opt_out = ["owasp-crs-v030301-id921120-protocolattack", "owasp-crs-v030301-id921150-protocolattack"] },
    ]
    content {
      description = rule.value.description
      action      = "deny(403)"
      priority    = rule.value.priority
      preview     = !var.cloud_armor_waf_enabled
      match {
        expr {
          expression = "evaluatePreconfiguredWaf('${rule.value.waf}', {'sensitivity': 1${length(rule.value.opt_out) > 0 ? ", 'opt_out_rule_ids': [${join(", ", formatlist("'%s'", rule.value.opt_out))}]" : ""}})"
        }
      }
    }
  }

  rule {
    description = "Account endpoint rate limit"
    action      = "throttle"
    priority    = 2000
    preview     = !var.cloud_armor_auth_throttle_enabled
    match {
      expr {
        expression = "request.method == 'POST' && (request.path.startsWith('/accounts/') || request.path.startsWith('/identity/'))"
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = var.cloud_armor_auth_rate_limit
        interval_sec = 60
      }
    }
  }

  rule {
    description = "General rate limit"
    action      = "throttle"
    priority    = 3000
    preview     = !var.cloud_armor_throttle_enabled
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = var.cloud_armor_rate_limit
        interval_sec = 60
      }
    }
  }

  rule {
    description = "Default Rule"
    action      = "allow"
    priority    = "2147483647"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }
}

output "load_balancer_ip_address" {
  description = "The IP address to point the HydroServer domain's DNS A record at."
  value       = google_compute_global_address.hydroserver_ip_address.address
}
