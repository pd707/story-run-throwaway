# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

# Private Service Access range reserved for the Cloud SQL private IP (later story).
resource "google_compute_global_address" "psa" {
  project       = var.project_id
  name          = "orders-psa-range"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = var.psa_address
  prefix_length = var.psa_prefix_length
  network       = google_compute_network.vpc.id
  labels        = local.labels

  lifecycle {
    precondition {
      condition     = cidrhost(local.psa_cidr, 0) == var.psa_address
      error_message = "psa_address (${var.psa_address}) must be the network address of ${local.psa_cidr} (on the /${var.psa_prefix_length} boundary)."
    }
  }
}

resource "google_service_networking_connection" "psa" {
  network                 = google_compute_network.vpc.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.psa.name]

  # Do not block destroy on the producer-side peering Cloud SQL may still hold;
  # deleting the VPC removes the peering.
  deletion_policy = "ABANDON"

  depends_on = [google_project_service.apis["servicenetworking.googleapis.com"]]
}
