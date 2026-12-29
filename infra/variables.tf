# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.
#
# Validation blocks reference only their own variable so they work on every
# Terraform >= 1.7 (cross-variable validation needs >= 1.9). Cross-variable
# checks (subnet vs PSA overlap) live in resource lifecycle preconditions.

variable "project_id" {
  description = "GCP project id of the scratch project (team decides; example orders-migration-test)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project id: 6-30 chars, lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "region" {
  description = "Region for the subnet, router/NAT and bastion. Placeholder default; the team confirms it."
  type        = string
  default     = "europe-west2"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must look like a GCP region, e.g. europe-west2."
  }
}

variable "zone" {
  description = "Zone for the bastion VM. Must be inside var.region."
  type        = string
  default     = "europe-west2-a"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+-[a-z]$", var.zone))
    error_message = "zone must look like a GCP zone, e.g. europe-west2-a."
  }
}

variable "network_name" {
  description = "Name of the VPC."
  type        = string
  default     = "orders-test-vpc"

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", var.network_name))
    error_message = "network_name must be a valid GCE resource name (RFC1035, max 63 chars)."
  }
}

variable "subnet_cidr" {
  description = "Primary CIDR of the bastion subnet. Example value; confirm it does not overlap corporate/on-prem ranges before the first apply."
  type        = string
  default     = "10.10.0.0/24"

  validation {
    condition     = can(cidrhost(var.subnet_cidr, 0))
    error_message = "subnet_cidr must be a valid IPv4 CIDR, e.g. 10.10.0.0/24."
  }
}

variable "psa_address" {
  description = "Start address of the Private Service Access range reserved for Cloud SQL. Example value; confirm it does not overlap corporate/on-prem ranges."
  type        = string
  default     = "10.20.0.0"

  validation {
    condition     = can(cidrhost("${var.psa_address}/32", 0))
    error_message = "psa_address must be a valid IPv4 address, e.g. 10.20.0.0."
  }
}

variable "psa_prefix_length" {
  description = "Prefix length of the Private Service Access range. A PSA range cannot be resized without disruption once in use."
  type        = number
  default     = 20

  validation {
    condition     = var.psa_prefix_length >= 16 && var.psa_prefix_length <= 24 && floor(var.psa_prefix_length) == var.psa_prefix_length
    error_message = "psa_prefix_length must be a whole number between 16 and 24."
  }
}

variable "bastion_machine_type" {
  description = "Machine type of the bastion VM."
  type        = string
  default     = "e2-micro"

  validation {
    condition     = length(trimspace(var.bastion_machine_type)) > 0
    error_message = "bastion_machine_type must not be empty."
  }
}

variable "operator_members" {
  description = "Principals allowed to open an IAP tunnel to the bastion and log in via OS Login, e.g. [\"user:alice@example.com\", \"group:sre@example.com\"]. Empty is valid: no operator bindings are created."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for m in var.operator_members : can(regex("^(user|group|serviceAccount):[^@\\s]+@[^@\\s]+$", m))
    ])
    error_message = "Each operator_members entry must start with user:, group: or serviceAccount: followed by an email address."
  }
}
