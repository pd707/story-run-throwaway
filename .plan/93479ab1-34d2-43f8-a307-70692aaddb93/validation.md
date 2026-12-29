# Validation

### Decision
There are two layers of evidence:
1. **Hermetic tests that the execution agent writes and runs.** No credentials, no remote state, no apply.
2. **A live read-back script the operator runs** against the scratch project. It produces the cloud-side evidence that AC1–AC3 require, which hermetic tests can't produce.

### 1. Hermetic checks (run in the workspace)
Command sequence, all of which must exit 0: `terraform fmt -check -recursive` → `terraform init -backend=false` → `terraform validate` → `terraform test`.

`infra/tests/network.tftest.hcl` uses `mock_provider "google" {}` with `command = plan` runs. Mocked values for computed attributes (the SA email, the network `id`) are supplied through `mock_resource` defaults, so the references resolve.

| Run | Asserts (maps to AC) |
|---|---|
| `vpc_and_subnet` | Exactly 1 network, `auto_create_subnetworks == false`. Exactly 1 subnet, `ip_cidr_range == var.subnet_cidr`, `private_ip_google_access == true`, region = `var.region` (AC2) |
| `psa` | 1 global address, `purpose == "VPC_PEERING"`, `address_type == "INTERNAL"`, `prefix_length == 20`. 1 `google_service_networking_connection` with `service == "servicenetworking.googleapis.com"` that references that range (AC2) |
| `firewall_iap_only` | Exactly 1 `google_compute_firewall` in the plan: INGRESS, allow `tcp` / `["22"]` only, `source_ranges == ["35.235.240.0/20"]`, `target_service_accounts` = the bastion SA. No rule in the module has `0.0.0.0/0` in its source ranges (AC2) |
| `nat_present` | Exactly 1 router and 1 `router_nat`, limited to the bastion subnet (AC2, NAT = 1 by decision) |
| `bastion_no_external_ip` | `length(network_interface[0].access_config) == 0`, Shielded VM on, `enable-oslogin == "TRUE"`, attached SA = the bastion SA (AC3) |
| `bastion_sa_least_privilege` | Exactly 1 `google_project_iam_member` whose member is the bastion SA, with role `roles/secretmanager.secretAccessor`. No `google_service_account_key` resource exists anywhere in the module (AC3) |
| `operator_access` | With `operator_members = ["user:op@example.com"]`: 1 `google_iap_tunnel_instance_iam_member` with `roles/iap.tunnelResourceAccessor` on the bastion. With `operator_members = []`: 0 such bindings (AC3, authorised vs. unauthorised principals) |
| `labels` | Bastion and PSA address carry `workload = "orders-migration-test"` |
| `bad_cidr_rejected` | `expect_failures = [var.subnet_cidr]` for `"10.10.0.0/33"` |
| `overlap_rejected` | `expect_failures` on the subnet precondition when `subnet_cidr = "10.20.1.0/24"` overlaps the PSA range |
| `idempotency_guards` | Static checks that support AC1: the boot-disk image is in `ignore_changes`, and every API resource has `disable_on_destroy = false` |

A plan can't prove the live behaviour in AC1 (second apply reports 0 changes), the read-backs in AC2, or the real tunnel and API calls in AC3. The tests above prove the configuration *encodes* them, and section 2 below proves them live.

### 2. Live evidence (operator-run, `infra/scripts/verify_live.sh`)
A bash script that reads everything back from the cloud APIs through `gcloud`, never from Terraform state. It prints PASS/FAIL per check and exits non-zero on any FAIL. **A resource that can't be read back counts as FAIL.**
- **AC1:** the runbook records `terraform apply` (exit 0), then `terraform plan -detailed-exitcode` (must exit 0, meaning no changes), then a second `terraform apply` that reports `0 added, 0 changed, 0 destroyed`.
- **AC2:**
  - `gcloud compute networks describe`: `autoCreateSubnetworks=false`.
  - `subnets list --network`: count = 1, CIDR matches, `privateIpGoogleAccess=true`.
  - `addresses list --global --filter=purpose=VPC_PEERING`: count = 1, prefix 20.
  - `gcloud services vpc-peerings list --network`: 1 peering for `servicenetworking`. `networks peerings list`: state `ACTIVE`.
  - `firewall-rules list` (project-wide): exactly 1 ingress rule allowing tcp:22, with source `35.235.240.0/20` only and target = the bastion SA. 0 rules with `0.0.0.0/0` ingress.
  - `routers nats list`: exactly 1.
- **AC3:**
  - `instances describe`: 0 `accessConfigs`.
  - `projects get-iam-policy --flatten` filtered on the bastion SA: exactly 1 role, `roles/secretmanager.secretAccessor`.
  - `iam service-accounts keys list --managed-by=user`: 0 keys.
  - **Authorised tunnel:** `gcloud compute ssh --tunnel-through-iap` as an operator in `operator_members` runs `psql --version` (expects 16.x).
  - **Unauthorised tunnel:** the same command as a principal without the role (passed in as a second gcloud configuration) must fail with a permission-denied/4033 error.
  - **Private Google Access:** from the bastion, `curl -s -H "Authorization: Bearer $(gcloud auth print-access-token)" https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets` returns HTTP 200. `getent hosts secretmanager.googleapis.com` resolves, and the instance has no external IP.
- The script output is saved as the evidence record for the story.

### Edge cases and error handling
- The default VPC or its `default-allow-ssh` rule is still present: the live AC2 check FAILs and points to the README cleanup step.
- The PGDG install fails at boot: the AC3 authorised-tunnel check FAILs on the `psql --version` step. The fix is to re-run the startup script.
- An IAM change hasn't propagated yet: the tunnel checks retry up to 3 times with a 30 s backoff before reporting FAIL.
- `operator_members` is empty: valid. The module applies with no operator bindings, and the tunnel check is skipped with a FAIL that names the missing variable.
