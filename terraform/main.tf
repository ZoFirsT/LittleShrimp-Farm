# ══════════════════════════════════════════════════════════════
# OpenClaw Farm — Terraform (Budget Edition)
# ~$53/month | GKE Standard | Static IP | no domain needed
# Region: asia-southeast1 (Singapore — ใกล้ไทย)
# ══════════════════════════════════════════════════════════════

terraform {
  required_version = ">= 1.7.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
  # Local state สำหรับเริ่มต้น
  # เปลี่ยนเป็น GCS backend ได้หลัง setup เสร็จ:
  # backend "gcs" { bucket = "openclaw-tf-state"; prefix = "state" }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# ─────────────────────────────────────────
# Variables
# ─────────────────────────────────────────
variable "project_id" { default = "openclaw-farm" }
variable "region"     { default = "asia-southeast1" }
variable "zone"       { default = "asia-southeast1-a" }
variable "node_machine_type" {
  default     = "e2-standard-2"
  description = "e2-medium=$13 e2-standard-2=$48 e2-standard-4=$96"
}
variable "use_spot" {
  default     = false
  description = "true = Spot VM (~60% cheaper, preemptible)"
}

# ─────────────────────────────────────────
# APIs
# ─────────────────────────────────────────
locals {
  apis = [
    "container.googleapis.com",
    "pubsub.googleapis.com",
    "artifactregistry.googleapis.com",
    "secretmanager.googleapis.com",
    "cloudbuild.googleapis.com",
    "compute.googleapis.com",
    "iam.googleapis.com",
  ]
  registry = "${var.region}-docker.pkg.dev/${var.project_id}/openclaw"
}

resource "google_project_service" "apis" {
  for_each           = toset(local.apis)
  service            = each.key
  disable_on_destroy = false
}

# ─────────────────────────────────────────
# Network
# ─────────────────────────────────────────
resource "google_compute_network" "vpc" {
  name                    = "openclaw-vpc"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.apis]
}

resource "google_compute_subnetwork" "subnet" {
  name          = "openclaw-subnet"
  ip_cidr_range = "10.0.0.0/20"
  region        = var.region
  network       = google_compute_network.vpc.id
  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = "10.1.0.0/16"
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = "10.2.0.0/20"
  }
}

resource "google_compute_firewall" "dashboard" {
  name    = "openclaw-dashboard"
  network = google_compute_network.vpc.name
  allow {
    protocol = "tcp"
    ports    = ["30080"]
  }
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["openclaw-node"]
}

resource "google_compute_firewall" "internal" {
  name    = "openclaw-internal"
  network = google_compute_network.vpc.name
  allow { protocol = "tcp" }
  allow { protocol = "udp" }
  allow { protocol = "icmp" }
  source_ranges = ["10.0.0.0/8"]
}

# ─────────────────────────────────────────
# Static IP (regional ~$3/mo)
# เข้า dashboard ที่ http://<static_ip>:30080
# ─────────────────────────────────────────
resource "google_compute_address" "static_ip" {
  name   = "openclaw-ip"
  region = var.region
}

# ─────────────────────────────────────────
# GKE Standard Cluster (single zone)
# ─────────────────────────────────────────
resource "google_container_cluster" "openclaw" {
  name     = "openclaw-cluster"
  location = var.zone

  remove_default_node_pool = true
  initial_node_count       = 1

  network    = google_compute_network.vpc.name
  subnetwork = google_compute_subnetwork.subnet.name

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  addons_config {
    http_load_balancing        { disabled = true }
    horizontal_pod_autoscaling { disabled = false }
    network_policy_config      { disabled = true }
  }

  logging_config    { enable_components = ["SYSTEM_COMPONENTS"] }
  monitoring_config { enable_components = ["SYSTEM_COMPONENTS"] }

  depends_on = [google_project_service.apis]
}

resource "google_container_node_pool" "main" {
  name       = "main-pool"
  cluster    = google_container_cluster.openclaw.name
  location   = var.zone
  node_count = 1

  node_config {
    machine_type = var.node_machine_type
    disk_size_gb = 50
    disk_type    = "pd-standard"
    spot         = var.use_spot
    image_type   = "COS_CONTAINERD"
    tags         = ["openclaw-node"]

    oauth_scopes = ["https://www.googleapis.com/auth/cloud-platform"]

    workload_metadata_config { mode = "GKE_METADATA" }

    # Root access for agents
    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = false
  }

  autoscaling {
    min_node_count = 1
    max_node_count = 2
  }
}

# ─────────────────────────────────────────
# Artifact Registry
# ─────────────────────────────────────────
resource "google_artifact_registry_repository" "openclaw" {
  location      = var.region
  repository_id = "openclaw"
  format        = "DOCKER"
  cleanup_policies {
    id     = "keep-5-latest"
    action = "KEEP"
    most_recent_versions { keep_count = 5 }
  }
  depends_on = [google_project_service.apis]
}

# ─────────────────────────────────────────
# Pub/Sub Topics & Subscriptions
# ─────────────────────────────────────────
locals {
  topics = ["openclaw-tasks", "openclaw-artifacts", "openclaw-reviews", "openclaw-alerts"]
  subs = {
    "BKD" = "openclaw-tasks"
    "FRD" = "openclaw-tasks"
    "ARC" = "openclaw-tasks"
    "DBA" = "openclaw-tasks"
    "OPS" = "openclaw-tasks"
    "AIM" = "openclaw-tasks"
    "SEC" = "openclaw-reviews"
    "QAT" = "openclaw-reviews"
    "CRV" = "openclaw-artifacts"
    "DOC" = "openclaw-artifacts"
    "PRF" = "openclaw-artifacts"
    "UXA" = "openclaw-artifacts"
    "ORC" = "openclaw-tasks"
  }
}

resource "google_pubsub_topic" "topics" {
  for_each                   = toset(local.topics)
  name                       = each.key
  message_retention_duration = "86400s"
  depends_on                 = [google_project_service.apis]
}

resource "google_pubsub_subscription" "subs" {
  for_each              = local.subs
  name                  = "${each.value}--${lower(each.key)}"
  topic                 = google_pubsub_topic.topics[each.value].name
  ack_deadline_seconds  = 60
  message_retention_duration = "86400s"
  retain_acked_messages = false
  retry_policy {
    minimum_backoff = "10s"
    maximum_backoff = "300s"
  }
}

# ─────────────────────────────────────────
# Secret Manager
# ─────────────────────────────────────────
resource "google_secret_manager_secret" "anthropic" {
  secret_id  = "anthropic-api-key"
  replication { auto {} }
  depends_on = [google_project_service.apis]
}

# ─────────────────────────────────────────
# Service Account + IAM (Workload Identity)
# ─────────────────────────────────────────
resource "google_service_account" "agent" {
  account_id   = "openclaw-agent"
  display_name = "OpenClaw Agent"
}

resource "google_project_iam_member" "pubsub"  {
  project = var.project_id
  role    = "roles/pubsub.editor"
  member  = "serviceAccount:${google_service_account.agent.email}"
}
resource "google_project_iam_member" "secrets" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.agent.email}"
}
resource "google_project_iam_member" "registry" {
  project = var.project_id
  role    = "roles/artifactregistry.reader"
  member  = "serviceAccount:${google_service_account.agent.email}"
}
resource "google_project_iam_member" "container" {
  project = var.project_id
  role    = "roles/container.developer"
  member  = "serviceAccount:${google_service_account.agent.email}"
}
resource "google_service_account_iam_member" "wi" {
  service_account_id = google_service_account.agent.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[openclaw/openclaw-sa]"
}

# Cloud Build SA needs to push to registry
resource "google_project_iam_member" "build_registry" {
  project = var.project_id
  role    = "roles/artifactregistry.writer"
  member  = "serviceAccount:${data.google_project.proj.number}@cloudbuild.gserviceaccount.com"
}
resource "google_project_iam_member" "build_gke" {
  project = var.project_id
  role    = "roles/container.developer"
  member  = "serviceAccount:${data.google_project.proj.number}@cloudbuild.gserviceaccount.com"
}

data "google_project" "proj" { project_id = var.project_id }

# ─────────────────────────────────────────
# Outputs
# ─────────────────────────────────────────
output "static_ip"    { value = google_compute_address.static_ip.address }
output "dashboard_url"{ value = "http://${google_compute_address.static_ip.address}:30080" }
output "registry"     { value = local.registry }
output "cluster_zone" { value = var.zone }
output "connect_cmd"  {
  value = "gcloud container clusters get-credentials openclaw-cluster --zone ${var.zone} --project ${var.project_id}"
}
output "cost_estimate" {
  value = var.use_spot ? "~$22/month (spot)" : "~$53/month (on-demand)"
}
