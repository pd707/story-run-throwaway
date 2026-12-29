# infra/: network and IAP bastion (Terraform)

This is a flat, hand-written Terraform root module with no submodules. It builds the private network path into the scratch project:

| Object | Name | Notes |
|---|---|---|
| VPC | `orders-test-vpc` (`var.network_name`) | `auto_create_subnetworks = false`, regional routing |
| Subnet | `orders-bastion-subnet` | `10.10.0.0/24` (`var.subnet_cidr`), Private Google Access on |
| PSA range | `orders-psa-range` | global address, `VPC_PEERING`, `10.20.0.0/20` |
| PSA connection | `servicenetworking.googleapis.com` | `deletion_policy = "ABANDON"` |
| Firewall | `orders-allow-iap-ssh` | the only rule: INGRESS tcp:22 from `35.235.240.0/20` to the bastion SA |
| Router + NAT | `orders-router` / `orders-nat` | outbound only, bastion subnet only, logs errors only |
| Bastion VM | `orders-bastion` | `e2-micro`, Debian 12, **no external IP**, Shielded VM, OS Login |
| Bastion SA | `orders-bastion@<project>.iam.gserviceaccount.com` | only `roles/secretmanager.secretAccessor`, no keys |
| Operator IAM | per entry in `operator_members` | `iap.tunnelResourceAccessor` on the bastion only, `compute.osLogin`, `iam.serviceAccountUser` on the bastion SA only |

Cloud SQL, the database and the secrets belong to later stories. They use the outputs `network_id`, `network_self_link`, `subnet_self_link`, `psa_range_name`, `psa_connection_id`, `bastion_name`, `bastion_zone`, `bastion_sa_email` and `iap_ssh_command`.

**Cloud NAT is in scope by decision.** At first boot the bastion's startup script (`startup.sh`) installs `postgresql-client-16` and `jq` from the PGDG apt repository, so the live check expects **exactly 1** NAT gateway. NAT gives outbound access only and opens no inbound path. If the install failed at boot (for example because `apt.postgresql.org` was unreachable), re-run it safely on the bastion:

```bash
sudo google_metadata_script_runner startup
```

## Prerequisites

- Terraform **>= 1.7** (needed for `mock_provider` in `terraform test`), `hashicorp/google ~> 6.0`.
- The `gcloud` CLI, logged in (`gcloud auth login` and `gcloud auth application-default login`).
- `jq` and `bash` (for `scripts/verify_live.sh`).
- The principal that runs `terraform apply` needs **Owner** on the scratch project, or all of: Compute Network Admin, Service Networking Admin, Security Admin, Service Account Admin and Project IAM Admin. It also needs Service Usage Admin to enable the APIs.
- State is local by default. To use a GCS bucket, uncomment the `gcs` backend block in `versions.tf`.

## Pre-apply checks (do these before the first apply)

1. **Confirm the CIDRs.** Check that the subnet `10.10.0.0/24` and the PSA range `10.20.0.0/20` don't overlap any corporate, on-prem or peered range. Both are examples. You can't resize the PSA range without disruption once Cloud SQL uses it. Terraform rejects a subnet that overlaps the PSA range (a precondition on the subnet), but it can't see your corporate ranges.
2. **Delete the auto-created `default` network** if the project has one. Its `default-allow-ssh` rule allows `0.0.0.0/0`, which fails AC2 ("no other rule allows ingress from 0.0.0.0/0"). Terraform doesn't manage the project, so this is a manual step:

   ```bash
   gcloud compute firewall-rules delete default-allow-ssh default-allow-rdp default-allow-icmp default-allow-internal --project "$PROJECT"
   gcloud compute networks delete default --project "$PROJECT"
   ```

   `verify_live.sh` checks this and prints a hint pointing back to this step if any rule still allows an any-IP source.

## Variables

```bash
cd infra
cp terraform.tfvars.example terraform.tfvars   # terraform.tfvars is gitignored
# edit project_id, region, zone, CIDRs and operator_members
```

`operator_members` lists `user:`, `group:` or `serviceAccount:` principals that may open the IAP tunnel. An empty list is valid: the module applies with no operator bindings.

## Apply, re-plan, re-apply (AC1)

```bash
cd infra
terraform init
terraform apply -var-file=terraform.tfvars                      # must exit 0 with 0 errors
terraform plan  -var-file=terraform.tfvars -detailed-exitcode   # must exit 0 (no changes)
terraform apply -var-file=terraform.tfvars                      # must report: 0 added, 0 changed, 0 destroyed
```

`verify_live.sh --ac1 --var-file terraform.tfvars` runs the same sequence non-interactively and records it in the evidence log. Two settings keep the second apply clean:
- The boot-disk image is in `ignore_changes`, so a newer `debian-12` image doesn't show up as drift.
- The APIs use `disable_on_destroy = false`.

## Live read-back: `scripts/verify_live.sh` (AC1–AC3)

The script reads every object back from the cloud APIs (`gcloud ... --format=json` + `jq`), never from Terraform state. It prints `PASS`/`FAIL` per check and exits non-zero on any FAIL. A read-back error, an empty result or a missing input also counts as FAIL. The output is tee'd to `infra/evidence/verify_live-<timestamp>.log` (gitignored). Keep that file as the story's evidence record.

```
scripts/verify_live.sh --project P --region R --zone Z
                       [--network orders-test-vpc] [--subnet-cidr 10.10.0.0/24] [--psa-prefix 20]
                       [--operator-config CFG] [--unauth-config CFG]
                       [--ac1 --var-file F]
```

### Set up the two gcloud configurations (AC3 tunnel checks)

The tunnel checks run `gcloud compute ssh --tunnel-through-iap` under a named gcloud configuration through `CLOUDSDK_ACTIVE_CONFIG_NAME`:

```bash
# authorised principal: must be listed in operator_members
gcloud config configurations create orders-op --no-activate
CLOUDSDK_ACTIVE_CONFIG_NAME=orders-op gcloud auth login operator@example.com
CLOUDSDK_ACTIVE_CONFIG_NAME=orders-op gcloud config set project "$PROJECT"

# unauthorised principal: must NOT hold roles/iap.tunnelResourceAccessor
gcloud config configurations create orders-unauth --no-activate
CLOUDSDK_ACTIVE_CONFIG_NAME=orders-unauth gcloud auth login someone-else@example.com
# (or: gcloud auth activate-service-account --key-file=... for a throwaway SA with no roles)
CLOUDSDK_ACTIVE_CONFIG_NAME=orders-unauth gcloud config set project "$PROJECT"
```

Full run:

```bash
cd infra
scripts/verify_live.sh --project "$PROJECT" --region europe-west2 --zone europe-west2-a \
  --operator-config orders-op --unauth-config orders-unauth \
  --ac1 --var-file terraform.tfvars
```

### What it checks

- **AC1** (`--ac1`): `terraform init`, then `apply` (exit 0), then `plan -detailed-exitcode` (exit 0), then a second `apply` whose output contains `0 added, 0 changed, 0 destroyed`.
- **AC2:**
  - The network has `autoCreateSubnetworks=false`.
  - It has exactly 1 subnet, with the expected name, CIDR, region and `privateIpGoogleAccess=true`.
  - The project has exactly 1 `VPC_PEERING` global address (`orders-psa-range`, the expected prefix, on the VPC).
  - Exactly 1 `servicenetworking` connection reserves that range, and the `servicenetworking-googleapis-com` peering is `ACTIVE`.
  - Project-wide, exactly 1 INGRESS rule allows tcp:22 (protocol `all`, no ports and port ranges covering 22 count too). That rule is `orders-allow-iap-ssh`, with sources exactly `["35.235.240.0/20"]`, target exactly the bastion SA and no target tags.
  - 0 INGRESS rules have a `0.0.0.0/0` or `::/0` source.
  - Exactly 1 router `orders-router` on the VPC, and exactly 1 Cloud NAT in the project (`orders-nat`).
- **AC3:**
  - The bastion has 0 `accessConfigs` (and 0 IPv6 access configs) and runs as the bastion SA.
  - In the project IAM policy, the SA holds exactly the role set `["roles/secretmanager.secretAccessor"]`.
  - The SA has 0 user-managed keys.
  - **Authorised tunnel:** SSH as `--operator-config` returns `psql (PostgreSQL) 16.x`.
  - **Unauthorised tunnel:** SSH as `--unauth-config` fails, with output matching `4033|permission|denied|not authorized`.
  - **Private Google Access** (over the authorised tunnel):
    - `getent hosts secretmanager.googleapis.com` resolves.
    - The metadata server reports no external IP (HTTP 404 on `access-configs/0/external-ip`).
    - `GET https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets`, with the VM's token, gets an answer from the API. **HTTP 200 passes. HTTP 403 `PERMISSION_DENIED` also passes.** The bastion SA holds only `secretAccessor`, which doesn't include `secretmanager.secrets.list`, so 403 is the expected least-privilege answer. It still proves that the API resolved and responded over Private Google Access. A connection failure (`000`) or any other code fails.
  - Each tunnel check retries up to 3 times with a 30 s backoff, so IAM propagation can finish. A missing `--operator-config` or `--unauth-config` is a FAIL that names the missing input.

## IAP SSH to the bastion

```bash
terraform output -raw iap_ssh_command
# gcloud compute ssh orders-bastion --zone <zone> --project <project> --tunnel-through-iap
```

On the bastion, `/etc/profile.d/orders.sh` sets `PGDATABASE=orders` and `PGSSLMODE=require`.

## Destroy

```bash
terraform destroy -var-file=terraform.tfvars
```

- The PSA connection uses `deletion_policy = "ABANDON"`, so `destroy` doesn't get stuck on a producer-side peering that Cloud SQL still holds. Deleting the VPC cleans the peering up. This is the documented provider pattern. Destroy the Cloud SQL stories first.
- APIs (`compute`, `servicenetworking`, `iap`, `secretmanager`) are **not** disabled on destroy (`disable_on_destroy = false`).

## Hermetic tests (no credentials, no apply)

```bash
cd infra
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
terraform test
```

`tests/network.tftest.hcl` uses `mock_provider "google"` with `mock_resource` defaults for computed values. Runs that need provider-computed values (the SA email, subnet ids) use `command = apply` against the mock provider. Those runs write only to in-memory test state and call no API. All other runs use `command = plan`. The 13 runs:

| Run | Asserts |
|---|---|
| `vpc_and_subnet` | `auto_create_subnetworks == false`; subnet CIDR, `private_ip_google_access`, region |
| `psa` | `VPC_PEERING`, `INTERNAL`, prefix 20, address `10.20.0.0`; connection service, reserved range `orders-psa-range`, `ABANDON` |
| `firewall_iap_only` | INGRESS, tcp/22 only, source `35.235.240.0/20` only, target = bastion SA |
| `nat_present` | `AUTO_ONLY`, `LIST_OF_SUBNETWORKS`, one subnetwork block |
| `nat_targets_bastion_subnet` | the NAT subnetwork is the bastion subnet |
| `bastion_no_external_ip` | 0 `access_config`, Shielded VM flags, OS Login + block project SSH keys, SA attached |
| `bastion_sa_least_privilege` | one `secretmanager.secretAccessor` binding for the SA; 0 operator project bindings by default |
| `operator_access_authorised` | with `["user:op@example.com"]`, 1 IAP tunnel binding `roles/iap.tunnelResourceAccessor` |
| `operator_access_none` | with `[]`, 0 IAP tunnel bindings |
| `labels` | `workload = "orders-migration-test"` on the bastion and the PSA address |
| `bad_cidr_rejected` | `10.10.0.0/33` fails `var.subnet_cidr` validation |
| `overlap_rejected` | `10.20.1.0/24` fails the subnet overlap precondition |
| `idempotency_guards` | 4 APIs, all `disable_on_destroy == false` |

**`terraform test` is the real gate.** `terraform validate` checks only the structure of the test file, not the references inside `assert` blocks. `terraform test` has not been run in the build workspace yet, so it is **pending: the operator or CI runs it**. If it fails because a mock default sets an attribute that isn't computed, remove that key from the `mock_resource` defaults. The likely candidate is `member` or `id` on `google_service_account`.

You can't assert `ignore_changes` on the boot image in `terraform test`. Only the live second apply (AC1) proves it.

### Static grep checks (run from `infra/`)

```bash
grep -c '^resource "google_compute_firewall"' *.tf | awk -F: '{s+=$2} END {print s}'   # expect 1
for p in '0.0.0.0/0' 'google_service_account_key' '_iam_policy' '_iam_binding'; do
  printf '%s: ' "$p"; cat *.tf | grep -c -- "$p"                                     # expect 0 each
done
```

Only additive `*_iam_member` resources are used. No firewall rule opens an any-IP source, and no service-account keys are created.
