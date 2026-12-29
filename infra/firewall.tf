# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.
#
# The ONLY firewall rule in this module. It targets the bastion service account
# (not a network tag, which any instance admin can edit). No other ingress rule exists.

resource "google_compute_firewall" "allow_iap_ssh" {
  project   = var.project_id
  name      = "orders-allow-iap-ssh"
  network   = google_compute_network.vpc.id
  direction = "INGRESS"
  priority  = 1000

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges           = [local.iap_range]
  target_service_accounts = [google_service_account.bastion.email]
}
