# Hermetic tests for the infra/ root module (Validation decision, layer 1).
#
# They run entirely against a mocked google provider: no credentials, no remote
# state, nothing is created in any cloud project. They prove that the
# configuration ENCODES the AC1-AC3 invariants; the live read-back is
# infra/scripts/verify_live.sh.
#
# Run from infra/:  terraform init -backend=false && terraform test
#
# Runs that only touch values known at plan time use `command = plan`. Runs that
# assert on provider-computed values (the bastion SA email used by the firewall
# rule, the IAM member and the instance service_account block) use
# `command = apply`; with mock_provider an apply only writes the mocked values
# into the test's in-memory state and never calls a Google API.

mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = {
      id     = "projects/test-proj/serviceAccounts/orders-bastion@test-proj.iam.gserviceaccount.com"
      email  = "orders-bastion@test-proj.iam.gserviceaccount.com"
      name   = "projects/test-proj/serviceAccounts/orders-bastion@test-proj.iam.gserviceaccount.com"
      member = "serviceAccount:orders-bastion@test-proj.iam.gserviceaccount.com"
    }
  }

  mock_resource "google_compute_network" {
    defaults = {
      id        = "projects/test-proj/global/networks/orders-test-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/test-proj/global/networks/orders-test-vpc"
    }
  }

  mock_resource "google_compute_subnetwork" {
    defaults = {
      id        = "projects/test-proj/regions/europe-west2/subnetworks/orders-bastion-subnet"
      self_link = "https://www.googleapis.com/compute/v1/projects/test-proj/regions/europe-west2/subnetworks/orders-bastion-subnet"
    }
  }

  mock_resource "google_compute_instance" {
    defaults = {
      id        = "projects/test-proj/zones/europe-west2-a/instances/orders-bastion"
      self_link = "https://www.googleapis.com/compute/v1/projects/test-proj/zones/europe-west2-a/instances/orders-bastion"
    }
  }
}

variables {
  project_id = "test-proj"
}

# AC2: 1 VPC with autoCreateSubnetworks=false; 1 subnet, confirmed CIDR, PGA on.
run "vpc_and_subnet" {
  command = plan

  assert {
    condition     = google_compute_network.vpc.auto_create_subnetworks == false
    error_message = "The VPC must be custom-mode (auto_create_subnetworks = false)."
  }

  assert {
    condition     = google_compute_network.vpc.name == "orders-test-vpc"
    error_message = "The VPC must be named from var.network_name (default orders-test-vpc)."
  }

  assert {
    condition     = google_compute_network.vpc.routing_mode == "REGIONAL"
    error_message = "The VPC routing mode must be REGIONAL."
  }

  assert {
    condition     = google_compute_subnetwork.bastion.ip_cidr_range == var.subnet_cidr && var.subnet_cidr == "10.10.0.0/24"
    error_message = "The subnet CIDR must equal var.subnet_cidr (default 10.10.0.0/24)."
  }

  assert {
    condition     = google_compute_subnetwork.bastion.private_ip_google_access == true
    error_message = "Private Google Access must be enabled on the bastion subnet."
  }

  assert {
    condition     = google_compute_subnetwork.bastion.region == var.region
    error_message = "The subnet must be in var.region."
  }
}

# AC2: 1 PSA global address (VPC_PEERING, INTERNAL, /20) + 1 servicenetworking peering.
run "psa" {
  command = plan

  assert {
    condition     = google_compute_global_address.psa.purpose == "VPC_PEERING"
    error_message = "The PSA address purpose must be VPC_PEERING."
  }

  assert {
    condition     = google_compute_global_address.psa.address_type == "INTERNAL"
    error_message = "The PSA address type must be INTERNAL."
  }

  assert {
    condition     = google_compute_global_address.psa.prefix_length == 20
    error_message = "The PSA prefix length must be 20 by default."
  }

  assert {
    condition     = google_compute_global_address.psa.address == "10.20.0.0"
    error_message = "The PSA range must start at 10.20.0.0 by default."
  }

  assert {
    condition     = google_service_networking_connection.psa.service == "servicenetworking.googleapis.com"
    error_message = "The PSA connection must target servicenetworking.googleapis.com."
  }

  assert {
    condition     = length(google_service_networking_connection.psa.reserved_peering_ranges) == 1 && google_service_networking_connection.psa.reserved_peering_ranges[0] == "orders-psa-range"
    error_message = "The PSA connection must reserve exactly the orders-psa-range address."
  }

  assert {
    condition     = google_service_networking_connection.psa.deletion_policy == "ABANDON"
    error_message = "The PSA connection must use deletion_policy = ABANDON."
  }
}

# AC2: exactly 1 ingress rule, tcp:22 from the IAP range only, targeting the bastion SA.
run "firewall_iap_only" {
  command = apply

  assert {
    condition     = google_compute_firewall.allow_iap_ssh.name == "orders-allow-iap-ssh"
    error_message = "The firewall rule must be named orders-allow-iap-ssh."
  }

  assert {
    condition     = google_compute_firewall.allow_iap_ssh.direction == "INGRESS"
    error_message = "The firewall rule must be INGRESS."
  }

  assert {
    condition     = length(google_compute_firewall.allow_iap_ssh.allow) == 1
    error_message = "The firewall rule must have exactly one allow block."
  }

  assert {
    condition     = alltrue([for a in google_compute_firewall.allow_iap_ssh.allow : a.protocol == "tcp" && toset(a.ports) == toset(["22"])])
    error_message = "The firewall rule must allow only tcp port 22."
  }

  assert {
    condition     = length(google_compute_firewall.allow_iap_ssh.deny) == 0
    error_message = "The firewall rule must not carry deny blocks."
  }

  assert {
    condition     = google_compute_firewall.allow_iap_ssh.source_ranges == toset(["35.235.240.0/20"])
    error_message = "The only source range must be the IAP range 35.235.240.0/20."
  }

  assert {
    condition     = !contains(tolist(google_compute_firewall.allow_iap_ssh.source_ranges), "0.0.0.0/0")
    error_message = "No firewall rule may allow ingress from 0.0.0.0/0."
  }

  assert {
    condition     = google_compute_firewall.allow_iap_ssh.target_service_accounts == toset(["orders-bastion@test-proj.iam.gserviceaccount.com"])
    error_message = "The firewall rule must target only the bastion service account."
  }

  assert {
    condition     = google_compute_firewall.allow_iap_ssh.target_service_accounts == toset([google_service_account.bastion.email])
    error_message = "The firewall target must be the bastion SA resource's email."
  }

  assert {
    condition     = length(google_compute_firewall.allow_iap_ssh.target_tags) == 0 && length(google_compute_firewall.allow_iap_ssh.source_tags) == 0
    error_message = "The firewall rule must target the service account, not network tags."
  }
}

# AC2: Cloud NAT is in scope by decision -> exactly 1 router + 1 NAT, bastion subnet only.
run "nat_present" {
  command = plan

  assert {
    condition     = google_compute_router.nat.name == "orders-router" && google_compute_router.nat.region == var.region
    error_message = "The router must be orders-router in var.region."
  }

  assert {
    condition     = google_compute_router_nat.nat.name == "orders-nat"
    error_message = "The NAT must be named orders-nat."
  }

  assert {
    condition     = google_compute_router_nat.nat.source_subnetwork_ip_ranges_to_nat == "LIST_OF_SUBNETWORKS"
    error_message = "The NAT must be limited to a list of subnetworks."
  }

  assert {
    condition     = length(google_compute_router_nat.nat.subnetwork) == 1
    error_message = "The NAT must cover exactly one subnetwork (the bastion subnet)."
  }

  assert {
    condition     = alltrue([for s in google_compute_router_nat.nat.subnetwork : toset(s.source_ip_ranges_to_nat) == toset(["ALL_IP_RANGES"])])
    error_message = "The NAT subnetwork entry must NAT ALL_IP_RANGES of the bastion subnet."
  }

  assert {
    condition     = google_compute_router_nat.nat.nat_ip_allocate_option == "AUTO_ONLY"
    error_message = "The NAT must use AUTO_ONLY external IPs."
  }

  assert {
    condition     = alltrue([for l in google_compute_router_nat.nat.log_config : l.enable == true && l.filter == "ERRORS_ONLY"])
    error_message = "NAT logging must be enabled with the ERRORS_ONLY filter."
  }
}

# AC2: the NAT subnetwork entry is the bastion subnet (needs the computed subnet id).
run "nat_targets_bastion_subnet" {
  command = apply

  assert {
    condition     = alltrue([for s in google_compute_router_nat.nat.subnetwork : s.name == google_compute_subnetwork.bastion.id])
    error_message = "The NAT subnetwork entry must be the bastion subnet."
  }
}

# AC3: no external IP, Shielded VM, OS Login, bastion SA attached.
run "bastion_no_external_ip" {
  command = apply

  assert {
    condition     = google_compute_instance.bastion.name == "orders-bastion" && google_compute_instance.bastion.zone == var.zone
    error_message = "The bastion must be orders-bastion in var.zone."
  }

  assert {
    condition     = length(google_compute_instance.bastion.network_interface) == 1
    error_message = "The bastion must have exactly one network interface."
  }

  assert {
    condition     = length(google_compute_instance.bastion.network_interface[0].access_config) == 0
    error_message = "The bastion must have no access_config (no external IPv4)."
  }

  assert {
    condition     = google_compute_instance.bastion.network_interface[0].subnetwork == google_compute_subnetwork.bastion.id
    error_message = "The bastion must sit in the bastion subnet."
  }

  assert {
    condition = (
      google_compute_instance.bastion.shielded_instance_config[0].enable_secure_boot == true &&
      google_compute_instance.bastion.shielded_instance_config[0].enable_vtpm == true &&
      google_compute_instance.bastion.shielded_instance_config[0].enable_integrity_monitoring == true
    )
    error_message = "The bastion must be a Shielded VM (secure boot, vTPM, integrity monitoring)."
  }

  assert {
    condition     = google_compute_instance.bastion.metadata["enable-oslogin"] == "TRUE"
    error_message = "OS Login must be enabled on the bastion."
  }

  assert {
    condition     = google_compute_instance.bastion.metadata["block-project-ssh-keys"] == "TRUE"
    error_message = "Project-wide SSH keys must be blocked on the bastion."
  }

  assert {
    condition     = length(google_compute_instance.bastion.service_account) == 1 && google_compute_instance.bastion.service_account[0].email == "orders-bastion@test-proj.iam.gserviceaccount.com"
    error_message = "The bastion must run as the bastion service account."
  }

  assert {
    condition     = google_compute_instance.bastion.service_account[0].email == google_service_account.bastion.email
    error_message = "The attached SA must be the module's bastion SA resource."
  }
}

# AC3: the bastion SA holds exactly one project role, secretAccessor.
run "bastion_sa_least_privilege" {
  command = apply

  assert {
    condition     = google_service_account.bastion.account_id == "orders-bastion"
    error_message = "The bastion SA must be orders-bastion."
  }

  assert {
    condition     = google_project_iam_member.bastion_secret_accessor.role == "roles/secretmanager.secretAccessor"
    error_message = "The bastion SA's project role must be roles/secretmanager.secretAccessor."
  }

  assert {
    condition     = google_project_iam_member.bastion_secret_accessor.member == "serviceAccount:orders-bastion@test-proj.iam.gserviceaccount.com"
    error_message = "The secretAccessor binding must be for the bastion SA."
  }

  assert {
    condition     = google_project_iam_member.bastion_secret_accessor.project == "test-proj"
    error_message = "The secretAccessor binding must be on var.project_id."
  }

  # With the default operator_members = [] the only project IAM member in the
  # module is the bastion SA's secretAccessor binding.
  assert {
    condition     = length(google_project_iam_member.operator) == 0
    error_message = "With no operators, no other project IAM member may exist."
  }
}

# AC3 (authorised principal): an operator gets the IAP tunnel role on the bastion only.
run "operator_access_authorised" {
  command = plan

  variables {
    operator_members = ["user:op@example.com"]
  }

  assert {
    condition     = length(google_iap_tunnel_instance_iam_member.operator) == 1
    error_message = "One operator must yield exactly one IAP tunnel binding."
  }

  assert {
    condition     = google_iap_tunnel_instance_iam_member.operator["user:op@example.com"].role == "roles/iap.tunnelResourceAccessor"
    error_message = "The operator IAP binding must be roles/iap.tunnelResourceAccessor."
  }

  assert {
    condition     = google_iap_tunnel_instance_iam_member.operator["user:op@example.com"].member == "user:op@example.com"
    error_message = "The IAP binding must be for the operator principal."
  }

  assert {
    condition = (
      google_iap_tunnel_instance_iam_member.operator["user:op@example.com"].instance == "orders-bastion" &&
      google_iap_tunnel_instance_iam_member.operator["user:op@example.com"].zone == var.zone
    )
    error_message = "The IAP binding must be scoped to the bastion instance only."
  }

  assert {
    condition     = length(google_project_iam_member.operator) == 1 && google_project_iam_member.operator["user:op@example.com"].role == "roles/compute.osLogin"
    error_message = "The operator must get roles/compute.osLogin."
  }

  assert {
    condition     = length(google_service_account_iam_member.operator) == 1 && google_service_account_iam_member.operator["user:op@example.com"].role == "roles/iam.serviceAccountUser"
    error_message = "The operator must get roles/iam.serviceAccountUser on the bastion SA."
  }
}

# AC3 (unauthorised principal): with no operators, nobody gets tunnel access.
run "operator_access_none" {
  command = plan

  variables {
    operator_members = []
  }

  assert {
    condition     = length(google_iap_tunnel_instance_iam_member.operator) == 0
    error_message = "With no operators there must be no IAP tunnel bindings."
  }

  assert {
    condition     = length(google_project_iam_member.operator) == 0 && length(google_service_account_iam_member.operator) == 0
    error_message = "With no operators there must be no operator IAM bindings."
  }
}

# Labels (TRD Landing Zone: cost attribution).
run "labels" {
  command = plan

  assert {
    condition     = google_compute_instance.bastion.labels["workload"] == "orders-migration-test"
    error_message = "The bastion must carry workload = orders-migration-test."
  }

  assert {
    condition     = google_compute_global_address.psa.labels["workload"] == "orders-migration-test"
    error_message = "The PSA address must carry workload = orders-migration-test."
  }
}

# Variable validation: an invalid CIDR is rejected.
run "bad_cidr_rejected" {
  command = plan

  variables {
    subnet_cidr = "10.10.0.0/33"
  }

  expect_failures = [var.subnet_cidr]
}

# Precondition: a subnet overlapping the PSA range is rejected.
run "overlap_rejected" {
  command = plan

  variables {
    subnet_cidr = "10.20.1.0/24"
  }

  expect_failures = [google_compute_subnetwork.bastion]
}

# AC1 support: APIs are never disabled on destroy (re-apply/destroy stays clean).
run "idempotency_guards" {
  command = plan

  assert {
    condition     = length(google_project_service.apis) == 4
    error_message = "Exactly 4 APIs must be enabled (compute, servicenetworking, iap, secretmanager)."
  }

  assert {
    condition     = alltrue([for s in google_project_service.apis : s.disable_on_destroy == false])
    error_message = "Every google_project_service must set disable_on_destroy = false."
  }

  assert {
    condition = toset(keys(google_project_service.apis)) == toset([
      "compute.googleapis.com",
      "servicenetworking.googleapis.com",
      "iap.googleapis.com",
      "secretmanager.googleapis.com",
    ])
    error_message = "The enabled APIs must be compute, servicenetworking, iap and secretmanager."
  }
}
