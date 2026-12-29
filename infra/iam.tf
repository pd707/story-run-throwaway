# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.
#
# Additive member-level IAM resources only; never authoritative policy or
# binding resources.

# The bastion SA's ONLY project role.
resource "google_project_iam_member" "bastion_secret_accessor" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.bastion.email}"

  depends_on = [google_project_service.apis["secretmanager.googleapis.com"]]
}

# Operators: IAP tunnel to the bastion instance only.
resource "google_iap_tunnel_instance_iam_member" "operator" {
  for_each = toset(var.operator_members)

  project  = var.project_id
  zone     = google_compute_instance.bastion.zone
  instance = google_compute_instance.bastion.name
  role     = "roles/iap.tunnelResourceAccessor"
  member   = each.value

  depends_on = [google_project_service.apis["iap.googleapis.com"]]
}

# Operators: OS Login on the project (instance metadata enables OS Login).
resource "google_project_iam_member" "operator" {
  for_each = toset(var.operator_members)

  project = var.project_id
  role    = "roles/compute.osLogin"
  member  = each.value
}

# Operators: OS Login requires serviceAccountUser on the instance's attached SA.
# Scoped to the bastion SA only.
resource "google_service_account_iam_member" "operator" {
  for_each = toset(var.operator_members)

  service_account_id = google_service_account.bastion.name
  role               = "roles/iam.serviceAccountUser"
  member             = each.value
}
