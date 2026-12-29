# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

locals {
  required_apis = toset([
    "compute.googleapis.com",
    "servicenetworking.googleapis.com",
    "iap.googleapis.com",
    "secretmanager.googleapis.com",
  ])
}

resource "google_project_service" "apis" {
  for_each = local.required_apis

  project = var.project_id
  service = each.value

  # Never disable a (possibly shared) API on destroy; also keeps re-apply clean.
  disable_on_destroy         = false
  disable_dependent_services = false
}
