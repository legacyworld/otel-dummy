terraform {
  required_version = ">= 1.5"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

locals {
  keep_until = var.keep_until

  # GCP labels: keys/values must be lowercase letters, digits, "_" or "-"
  labels = {
    division   = "field"
    org        = "sa"
    keep-until = local.keep_until
    team       = var.team
    project    = var.owner
  }
}

data "google_compute_network" "default" {
  name = "default"
}

# IAP (35.235.240.0/20) 経由の SSH のみ許可。firewall はラベル非対応
resource "google_compute_firewall" "allow_iap_ssh" {
  name    = "${var.vm_name}-allow-iap-ssh"
  network = data.google_compute_network.default.name

  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"]
  target_tags   = [var.vm_name]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# 承認UI(server.py, :3000)公開。Elastic Cloud の Workflow から呼ぶ。firewall はラベル非対応
resource "google_compute_firewall" "allow_approval_ui" {
  name    = "${var.vm_name}-allow-approval-ui"
  network = data.google_compute_network.default.name

  direction     = "INGRESS"
  source_ranges = var.approval_source_ranges
  target_tags   = [var.vm_name]

  allow {
    protocol = "tcp"
    ports    = [tostring(var.approval_port)]
  }
}

# Workflow の URL が変わらないよう外部IPを固定する(VM を止めても維持。destroy で解放される)
resource "google_compute_address" "vm" {
  name         = "${var.vm_name}-ip"
  region       = var.region
  address_type = "EXTERNAL"
  labels       = local.labels
}

resource "google_compute_instance" "vm" {
  name         = var.vm_name
  machine_type = var.machine_type
  zone         = var.zone
  tags         = [var.vm_name]
  labels       = local.labels

  # アプリのセットアップは deploy/setup_vm.sh で行う(.env を安全に渡すため startup script には入れない)
  metadata_startup_script = <<-EOT
    #!/bin/bash
    set -e
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y git curl jq python3-venv
  EOT

  boot_disk {
    initialize_params {
      image  = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size   = var.disk_size_gb
      type   = "pd-balanced"
      labels = local.labels
    }
  }

  network_interface {
    network = data.google_compute_network.default.self_link

    access_config {
      nat_ip = google_compute_address.vm.address
    }
  }
}
