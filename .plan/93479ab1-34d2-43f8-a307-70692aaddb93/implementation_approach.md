# Implementation Approach

### Decision
A hand-written Terraform root module in `/workspace/project/infra/` builds the private network path and an IAP-only bastion. **Cloud NAT is in scope**: the bastion's startup script installs `postgresql-client-16` from the PostgreSQL (PGDG) apt repository, so AC2 expects **exactly 1 NAT gateway**. Cloud SQL, its database and the secrets are left to later stories. This module exposes the outputs those stories need.

```mermaid
flowchart LR
  OP[Operator gcloud] -->|IAP TCP 22| IAP[IAP range 35.235.240.0/20]
  IAP -->|fw allow-iap-ssh| BAS[Bastion VM no external IP]
  subgraph VPC[orders-test-vpc]
    SUB[Subnet 10.10.0.0/24 PGA on] --- BAS
    RTR[Cloud Router + NAT] --- SUB
  end
  BAS -->|Private Google Access| SM[Secret Manager API]
  BAS -->|outbound only| RTR
  RTR --> APT[PGDG apt repo]
  VPC ---|PSA peering| PSA[PSA range 10.20.0.0/20 for Cloud SQL]
```

### File layout (`infra/`)
| File | Contents |
|---|---|
| `versions.tf` | `terraform >= 1.7` (needed for `mock_provider` in `terraform test`), `hashicorp/google ~> 6.0`. Default backend is local. A commented-out `gcs` backend block is included for operators who want remote state |
| `providers.tf` | `google` provider with `project`, `region` and `zone` taken from variables |
| `variables.tf` | `project_id` (required), `region` (default `europe-west2`, team can override), `zone`, `network_name` (default `orders-test-vpc`), `subnet_cidr` (default `10.10.0.0/24`), `psa_address` (default `10.20.0.0`) + `psa_prefix_length` (default `20`), `bastion_machine_type` (default `e2-micro`), `operator_members` (list of `user:`/`group:` principals). Each variable has a `validation` block (valid CIDR, PSA prefix between 16 and 24) |
| `locals.tf` | `labels = { workload = "orders-migration-test" }`, plus the IAP range `35.235.240.0/20` as a constant |
| `apis.tf` | `google_project_service` for `compute`, `servicenetworking`, `iap`, `secretmanager`, all with `disable_on_destroy = false` so a destroy never disables a shared API |
| `network.tf` | `google_compute_network` (`auto_create_subnetworks = false`, `routing_mode = REGIONAL`). `google_compute_subnetwork` with `private_ip_google_access = true`. A `lifecycle.precondition` rejects a subnet CIDR that overlaps the PSA range |
| `psa.tf` | `google_compute_global_address` (`purpose = VPC_PEERING`, `address_type = INTERNAL`, explicit `address` + `prefix_length`, labels). `google_service_networking_connection` to `servicenetworking.googleapis.com` with `deletion_policy = "ABANDON"`, so `terraform destroy` doesn't get stuck on a producer-side peering that Cloud SQL still holds |
| `firewall.tf` | One rule, `orders-allow-iap-ssh`: `direction = INGRESS`, allow `tcp:22`, `source_ranges = ["35.235.240.0/20"]`, `target_service_accounts = [bastion SA]`. It targets the service account rather than a tag, because tags can be edited by anyone with instance-admin rights. No other rules are created |
| `nat.tf` | `google_compute_router` + `google_compute_router_nat`: `AUTO_ONLY` IPs, `LIST_OF_SUBNETWORKS` limited to the bastion subnet, error-only logging. NAT is outbound only and creates no inbound path |
| `bastion.tf` | `google_service_account` `orders-bastion` (no keys). `google_compute_instance` `orders-bastion`: `e2-micro`, `debian-cloud/debian-12`, **no `access_config` block**, Shielded VM (secure boot, vTPM, integrity monitoring), metadata `enable-oslogin = TRUE` and `block-project-ssh-keys = TRUE`, the SA attached with the `cloud-platform` scope, labels. `lifecycle.ignore_changes` on the boot-disk image, so a newer `debian-12` image doesn't show up as drift on the second apply |
| `startup.sh` (`templatefile`) | Idempotent: exits early if `psql --version` already reports 16. Otherwise adds the PGDG apt source with a `signed-by` key and installs `postgresql-client-16` and `jq`. Also writes `/etc/profile.d/orders.sh` with `PGDATABASE=orders`, `PGSSLMODE=require` |
| `iam.tf` | Bastion SA: **exactly one** project binding, `google_project_iam_member roles/secretmanager.secretAccessor`. Operators: `google_iap_tunnel_instance_iam_member roles/iap.tunnelResourceAccessor` scoped to **the bastion instance only**, `roles/compute.osLogin` on the project, and `roles/iam.serviceAccountUser` on the bastion SA only (OS Login requires this when an instance has an attached SA). Uses only additive `*_iam_member` resources, never authoritative `*_iam_policy` / `*_iam_binding` |
| `outputs.tf` | `network_id`, `network_self_link`, `subnet_self_link`, `psa_range_name`, `psa_connection_id` (the Cloud SQL story needs these for `private_network` and `depends_on`), `bastion_name`, `bastion_zone`, `bastion_sa_email`, `iap_ssh_command` |
| `terraform.tfvars.example` | Example values. The real `terraform.tfvars` and `*.tfstate*` are added to `.gitignore` |
| `tests/*.tftest.hcl`, `scripts/verify_live.sh` | See the Validation decision |
| `README.md` (infra section) | Prerequisites, pre-apply checks, apply/destroy, IAP SSH command |

### Pre-apply runbook steps (in README)
1. **Confirm the CIDRs**: check that `10.10.0.0/24` and `10.20.0.0/20` don't overlap any corporate or on-prem range. The PSA range can't be resized without disruption once it's in use.
2. **Remove the auto-created `default` network** if the project has one: `gcloud compute firewall-rules delete default-allow-ssh default-allow-rdp default-allow-icmp default-allow-internal`, then `gcloud compute networks delete default`. Otherwise `default-allow-ssh` (from `0.0.0.0/0`) breaks AC2's "no other rule allows ingress from 0.0.0.0/0". The project isn't managed by Terraform, so this stays a documented manual step, and the live check (Validation) verifies it.
3. The operator running `terraform apply` needs Owner, or Compute Network Admin + Service Networking Admin + Security Admin + Service Account Admin + Project IAM Admin.

### Rationale
- Every resource and setting comes straight from the story scope and the locked Networking / Landing Zone / Security decisions. A plain root module with no submodules is the smallest thing that is repeatable and destroys completely.
- Cloud NAT + startup script keeps the whole estate under one `terraform apply` (user decision). It provides a route out only, so "no public path into the estate" still holds.
- Targeting the firewall rule and IAP tunnel access at the instance and service account, rather than the whole project, follows least privilege without adding any resources.

### Tradeoffs & Risks
- The bastion has general outbound internet access through NAT. That's accepted, because it can't be reached inbound and the data is synthetic.
- The startup script depends on `apt.postgresql.org` being available at first boot. If the install fails, re-running it is safe (`sudo google_metadata_script_runner startup`).
- `deletion_policy = ABANDON` on the peering means destroy relies on deleting the VPC to clean the peering up. This is the documented provider pattern.
- The default region `europe-west2` is a placeholder. The TRD leaves project id and region to the team, and both are variables.
