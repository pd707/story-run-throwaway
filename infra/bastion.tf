# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

# Least-privilege identity of the bastion. No service-account key resource exists
# anywhere in this module.
resource "google_service_account" "bastion" {
  project      = var.project_id
  account_id   = "orders-bastion"
  display_name = "orders bastion (IAP-only, Secret Manager access only)"
}

resource "google_compute_instance" "bastion" {
  project      = var.project_id
  name         = "orders-bastion"
  machine_type = var.bastion_machine_type
  zone         = var.zone
  labels       = local.labels

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
    }
  }

  # No access_config block: the bastion has no external IP. Reached only via IAP.
  network_interface {
    subnetwork = google_compute_subnetwork.bastion.id
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
  }

  metadata_startup_script = templatefile("${path.module}/startup.sh", {})

  service_account {
    email  = google_service_account.bastion.email
    scopes = ["cloud-platform"]
  }

  lifecycle {
    # A newer debian-12 image must not show up as drift on re-apply (AC1).
    ignore_changes = [boot_disk[0].initialize_params[0].image]
  }

  depends_on = [
    google_project_service.apis["compute.googleapis.com"],
    google_compute_router_nat.nat,
  ]
}
