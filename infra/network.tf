# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

locals {
  # Integer [start, end] of the subnet and PSA ranges, used by the overlap
  # precondition below. Built from the octets of the network address and the
  # prefix length, so it works on every Terraform >= 1.7.
  subnet_octets = [for o in split(".", cidrhost(var.subnet_cidr, 0)) : tonumber(o)]
  subnet_start  = local.subnet_octets[0] * 16777216 + local.subnet_octets[1] * 65536 + local.subnet_octets[2] * 256 + local.subnet_octets[3]
  subnet_end    = local.subnet_start + pow(2, 32 - tonumber(split("/", var.subnet_cidr)[1])) - 1

  psa_octets = [for o in split(".", cidrhost(local.psa_cidr, 0)) : tonumber(o)]
  psa_start  = local.psa_octets[0] * 16777216 + local.psa_octets[1] * 65536 + local.psa_octets[2] * 256 + local.psa_octets[3]
  psa_end    = local.psa_start + pow(2, 32 - var.psa_prefix_length) - 1

  subnet_overlaps_psa = local.subnet_start <= local.psa_end && local.psa_start <= local.subnet_end
}

resource "google_compute_network" "vpc" {
  project                 = var.project_id
  name                    = var.network_name
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.apis["compute.googleapis.com"]]
}

resource "google_compute_subnetwork" "bastion" {
  project                  = var.project_id
  name                     = "orders-bastion-subnet"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true

  lifecycle {
    precondition {
      condition     = !local.subnet_overlaps_psa
      error_message = "subnet_cidr (${var.subnet_cidr}) overlaps the Private Service Access range (${local.psa_cidr}). Choose non-overlapping ranges."
    }

    precondition {
      condition     = startswith(var.zone, "${var.region}-")
      error_message = "zone (${var.zone}) must be inside region (${var.region})."
    }
  }
}
