# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

locals {
  # Applied to every labellable resource (TRD Landing Zone: Labels / Cost Attribution).
  labels = {
    workload = "orders-migration-test"
  }

  # Google's IAP TCP-forwarding source range. The only ingress source the
  # firewall allows (TRD Networking & Connectivity).
  iap_range = "35.235.240.0/20"

  # Private Service Access range reserved for Cloud SQL, in CIDR form.
  psa_cidr = "${var.psa_address}/${var.psa_prefix_length}"
}
