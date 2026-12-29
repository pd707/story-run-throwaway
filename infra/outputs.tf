# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

output "network_id" {
  description = "VPC id (Cloud SQL private_network)."
  value       = google_compute_network.vpc.id
}

output "network_self_link" {
  description = "VPC self link."
  value       = google_compute_network.vpc.self_link
}

output "subnet_self_link" {
  description = "Bastion subnet self link."
  value       = google_compute_subnetwork.bastion.self_link
}

output "psa_range_name" {
  description = "Name of the Private Service Access global address."
  value       = google_compute_global_address.psa.name
}

output "psa_connection_id" {
  description = "Service networking connection id (Cloud SQL depends_on this)."
  value       = google_service_networking_connection.psa.id
}

output "bastion_name" {
  description = "Bastion VM name."
  value       = google_compute_instance.bastion.name
}

output "bastion_zone" {
  description = "Bastion VM zone."
  value       = google_compute_instance.bastion.zone
}

output "bastion_sa_email" {
  description = "Email of the bastion service account."
  value       = google_service_account.bastion.email
}

output "iap_ssh_command" {
  description = "Command an operator runs to SSH to the bastion through IAP."
  value       = "gcloud compute ssh ${google_compute_instance.bastion.name} --zone ${google_compute_instance.bastion.zone} --project ${var.project_id} --tunnel-through-iap"
}
