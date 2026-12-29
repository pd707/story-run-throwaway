# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}
