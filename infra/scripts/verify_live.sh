#!/usr/bin/env bash
# verify_live.sh - live read-back evidence for the network + IAP bastion module.
#
# Reads every object back from the Google Cloud APIs (gcloud --format=json + jq),
# never from Terraform state. Prints PASS/FAIL per check and exits non-zero if
# any check fails. A read-back error or an empty result counts as FAIL.
#
# Usage:
#   verify_live.sh --project P --region R --zone Z
#                  [--network orders-test-vpc] [--subnet-cidr 10.10.0.0/24]
#                  [--psa-prefix 20]
#                  [--operator-config CFG] [--unauth-config CFG]
#                  [--ac1 --var-file F]
#
#   --operator-config  gcloud configuration of a principal listed in
#                      operator_members (holds roles/iap.tunnelResourceAccessor).
#   --unauth-config    gcloud configuration of a principal WITHOUT that role.
#   --ac1              run the AC1 apply / plan / re-apply sequence from infra/
#                      first (needs --var-file, e.g. terraform.tfvars).
#
# Output is tee'd to infra/evidence/verify_live-<timestamp>.log (gitignored).

set -uo pipefail

# ---------------------------------------------------------------- constants
SUBNET_NAME="orders-bastion-subnet"
PSA_NAME="orders-psa-range"
FW_NAME="orders-allow-iap-ssh"
ROUTER_NAME="orders-router"
NAT_NAME="orders-nat"
BASTION_NAME="orders-bastion"
IAP_RANGE="35.235.240.0/20"
EXPECTED_SA_ROLE="roles/secretmanager.secretAccessor"
PEERING_NAME="servicenetworking-googleapis-com"
TUNNEL_ATTEMPTS=3
TUNNEL_BACKOFF=30

# ---------------------------------------------------------------- arguments
PROJECT=""
REGION=""
ZONE=""
NETWORK="orders-test-vpc"
SUBNET_CIDR="10.10.0.0/24"
PSA_PREFIX="20"
OP_CONFIG=""
UNAUTH_CONFIG=""
RUN_AC1=0
VAR_FILE=""

usage() {
  sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="${2:-}"; shift 2 ;;
    --region) REGION="${2:-}"; shift 2 ;;
    --zone) ZONE="${2:-}"; shift 2 ;;
    --network) NETWORK="${2:-}"; shift 2 ;;
    --subnet-cidr) SUBNET_CIDR="${2:-}"; shift 2 ;;
    --psa-prefix) PSA_PREFIX="${2:-}"; shift 2 ;;
    --operator-config) OP_CONFIG="${2:-}"; shift 2 ;;
    --unauth-config) UNAUTH_CONFIG="${2:-}"; shift 2 ;;
    --ac1) RUN_AC1=1; shift ;;
    --var-file) VAR_FILE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$PROJECT" || -z "$REGION" || -z "$ZONE" ]]; then
  echo "ERROR: --project, --region and --zone are required." >&2
  usage >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SA_EMAIL="${BASTION_NAME}@${PROJECT}.iam.gserviceaccount.com"

if [[ -n "$VAR_FILE" ]]; then
  if [[ ! -f "$VAR_FILE" ]]; then
    echo "ERROR: --var-file $VAR_FILE does not exist." >&2
    exit 2
  fi
  VAR_FILE="$(cd "$(dirname "$VAR_FILE")" && pwd)/$(basename "$VAR_FILE")"
fi

# ---------------------------------------------------------------- evidence log
EVIDENCE_DIR="$INFRA_DIR/evidence"
mkdir -p "$EVIDENCE_DIR"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
LOG="$EVIDENCE_DIR/verify_live-${TS}.log"
exec > >(tee -a "$LOG") 2>&1

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

PASS_COUNT=0
FAIL_COUNT=0

pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo "PASS  [$1] $2"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo "FAIL  [$1] $2"; }
info() { echo "      $*"; }
section() { echo; echo "== $* =="; }

# gread <outvar> <gcloud args...>
# Runs gcloud with --project and --format=json. Stores the JSON in <outvar>.
# Returns non-zero (and prints stderr) on a read error or non-JSON output.
gread() {
  local __var="$1"; shift
  local out rc
  out="$(gcloud "$@" --project "$PROJECT" --format=json 2>"$TMPD/gerr")"
  rc=$?
  if [[ $rc -ne 0 ]]; then
    info "gcloud $* failed (exit $rc): $(tr '\n' ' ' < "$TMPD/gerr")"
    printf -v "$__var" '%s' ""
    return 1
  fi
  if ! jq -e . >/dev/null 2>&1 <<<"$out"; then
    info "gcloud $* returned non-JSON output"
    printf -v "$__var" '%s' ""
    return 1
  fi
  printf -v "$__var" '%s' "$out"
  return 0
}

echo "verify_live.sh  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "project=$PROJECT region=$REGION zone=$ZONE network=$NETWORK subnet_cidr=$SUBNET_CIDR psa_prefix=$PSA_PREFIX"
echo "bastion_sa=$SA_EMAIL operator_config=${OP_CONFIG:-<none>} unauth_config=${UNAUTH_CONFIG:-<none>}"
echo "log=$LOG"

# ---------------------------------------------------------------- preflight
section "Preflight"
for bin in gcloud jq; do
  if command -v "$bin" >/dev/null 2>&1; then
    pass PRE "$bin found ($(command -v "$bin"))"
  else
    fail PRE "$bin not found on PATH"
    echo; echo "SUMMARY: $PASS_COUNT passed, $FAIL_COUNT failed"; exit 1
  fi
done

# ================================================================= AC1
if [[ $RUN_AC1 -eq 1 ]]; then
  section "AC1 - apply, re-plan, re-apply (from $INFRA_DIR)"
  if [[ -z "$VAR_FILE" ]]; then
    fail AC1 "--ac1 needs --var-file (e.g. terraform.tfvars); AC1 not run"
  elif ! command -v terraform >/dev/null 2>&1; then
    fail AC1 "terraform not found on PATH; AC1 not run"
  else
    TF=(terraform -chdir="$INFRA_DIR")
    if "${TF[@]}" init -input=false -no-color > "$TMPD/init.log" 2>&1; then
      pass AC1 "terraform init exit 0"
    else
      cat "$TMPD/init.log"
      fail AC1 "terraform init failed"
    fi

    "${TF[@]}" apply -auto-approve -input=false -no-color -var-file="$VAR_FILE" 2>&1 | tee "$TMPD/apply1.log"
    rc=${PIPESTATUS[0]}
    if [[ $rc -eq 0 ]] && ! grep -q '^Error' "$TMPD/apply1.log"; then
      pass AC1 "first apply exit 0, 0 errors ($(grep -o 'Resources: .*' "$TMPD/apply1.log" | tail -1))"
    else
      fail AC1 "first apply exit $rc"
    fi

    "${TF[@]}" plan -detailed-exitcode -input=false -no-color -var-file="$VAR_FILE" 2>&1 | tee "$TMPD/plan.log"
    rc=${PIPESTATUS[0]}
    if [[ $rc -eq 0 ]]; then
      pass AC1 "plan -detailed-exitcode exit 0 (0 to add, 0 to change, 0 to destroy)"
    elif [[ $rc -eq 2 ]]; then
      fail AC1 "plan -detailed-exitcode exit 2: drift after first apply ($(grep -o 'Plan: .*' "$TMPD/plan.log" | tail -1))"
    else
      fail AC1 "plan -detailed-exitcode exit $rc (error)"
    fi

    "${TF[@]}" apply -auto-approve -input=false -no-color -var-file="$VAR_FILE" 2>&1 | tee "$TMPD/apply2.log"
    rc=${PIPESTATUS[0]}
    if [[ $rc -eq 0 ]] && grep -q '0 added, 0 changed, 0 destroyed' "$TMPD/apply2.log"; then
      pass AC1 "second apply: 0 added, 0 changed, 0 destroyed"
    else
      fail AC1 "second apply exit $rc, output does not report '0 added, 0 changed, 0 destroyed'"
    fi
  fi
else
  section "AC1 - skipped (pass --ac1 --var-file F to run apply / plan / re-apply)"
fi

# ================================================================= AC2
section "AC2 - network objects read back from the cloud APIs"

# --- VPC
if gread NET_JSON compute networks describe "$NETWORK"; then
  auto="$(jq -r '.autoCreateSubnetworks' <<<"$NET_JSON")"
  if [[ "$auto" == "false" ]]; then
    pass AC2 "network $NETWORK exists with autoCreateSubnetworks=false"
  else
    fail AC2 "network $NETWORK autoCreateSubnetworks=$auto (expected false)"
  fi
else
  fail AC2 "network $NETWORK could not be read back"
fi

# --- Subnet
if gread SUBNETS_JSON compute networks subnets list --network="$NETWORK"; then
  n="$(jq 'length' <<<"$SUBNETS_JSON")"
  if [[ "$n" -eq 1 ]]; then
    pass AC2 "network $NETWORK has exactly 1 subnet"
    s_name="$(jq -r '.[0].name' <<<"$SUBNETS_JSON")"
    s_cidr="$(jq -r '.[0].ipCidrRange' <<<"$SUBNETS_JSON")"
    s_region="$(jq -r '.[0].region | split("/") | last' <<<"$SUBNETS_JSON")"
    s_pga="$(jq -r '.[0].privateIpGoogleAccess' <<<"$SUBNETS_JSON")"
    if [[ "$s_name" == "$SUBNET_NAME" && "$s_cidr" == "$SUBNET_CIDR" && "$s_region" == "$REGION" && "$s_pga" == "true" ]]; then
      pass AC2 "subnet $s_name: cidr=$s_cidr region=$s_region privateIpGoogleAccess=$s_pga"
    else
      fail AC2 "subnet mismatch: name=$s_name cidr=$s_cidr region=$s_region privateIpGoogleAccess=$s_pga (expected $SUBNET_NAME $SUBNET_CIDR $REGION true)"
    fi
  else
    fail AC2 "network $NETWORK has $n subnets (expected exactly 1): $(jq -c '[.[] | {name, ipCidrRange, region: (.region|split("/")|last)}]' <<<"$SUBNETS_JSON")"
  fi
else
  fail AC2 "subnets of $NETWORK could not be read back"
fi

# --- PSA global address (project-wide: 0 unexpected ranges)
if gread ADDR_JSON compute addresses list --global --filter="purpose=VPC_PEERING"; then
  n="$(jq 'length' <<<"$ADDR_JSON")"
  if [[ "$n" -eq 1 ]]; then
    a_name="$(jq -r '.[0].name' <<<"$ADDR_JSON")"
    a_prefix="$(jq -r '.[0].prefixLength' <<<"$ADDR_JSON")"
    a_addr="$(jq -r '.[0].address' <<<"$ADDR_JSON")"
    a_net="$(jq -r '(.[0].network // "") | split("/") | last' <<<"$ADDR_JSON")"
    if [[ "$a_name" == "$PSA_NAME" && "$a_prefix" == "$PSA_PREFIX" && "$a_net" == "$NETWORK" ]]; then
      pass AC2 "exactly 1 VPC_PEERING global address: $a_name $a_addr/$a_prefix on $a_net"
    else
      fail AC2 "VPC_PEERING address mismatch: name=$a_name $a_addr/$a_prefix network=$a_net (expected $PSA_NAME /$PSA_PREFIX on $NETWORK)"
    fi
  else
    fail AC2 "$n VPC_PEERING global addresses in project (expected exactly 1)"
  fi
else
  fail AC2 "VPC_PEERING global addresses could not be read back"
fi

# --- servicenetworking connection
if gread VPCP_JSON services vpc-peerings list --network="$NETWORK"; then
  n="$(jq '[.[] | select((.service // "") | test("servicenetworking.googleapis.com$"))] | length' <<<"$VPCP_JSON")"
  if [[ "$n" -eq 1 ]]; then
    ranges="$(jq -r '[.[] | select((.service // "") | test("servicenetworking.googleapis.com$"))][0].reservedPeeringRanges // [] | join(",")' <<<"$VPCP_JSON")"
    if [[ ",$ranges," == *",$PSA_NAME,"* ]]; then
      pass AC2 "exactly 1 servicenetworking connection on $NETWORK (reserved ranges: $ranges)"
    else
      fail AC2 "servicenetworking connection does not reserve $PSA_NAME (reserved ranges: ${ranges:-<none>})"
    fi
  else
    fail AC2 "$n servicenetworking connections on $NETWORK (expected exactly 1)"
  fi
else
  fail AC2 "servicenetworking connections on $NETWORK could not be read back"
fi

# --- peering state
if gread PEER_JSON compute networks peerings list --network="$NETWORK"; then
  state="$(jq -r --arg p "$PEERING_NAME" '[.[].peerings[]? | select(.name == $p)] | if length == 1 then .[0].state else "COUNT=\(length)" end' <<<"$PEER_JSON")"
  if [[ "$state" == "ACTIVE" ]]; then
    pass AC2 "peering $PEERING_NAME on $NETWORK is ACTIVE"
  else
    fail AC2 "peering $PEERING_NAME on $NETWORK state=$state (expected exactly 1, ACTIVE)"
  fi
else
  fail AC2 "peerings of $NETWORK could not be read back"
fi

# --- Firewall (project-wide)
# A rule "allows tcp:22" when an allowed entry has protocol tcp or all and either
# no ports (= all ports), port 22, or a port range covering 22.
JQ_ALLOWS_SSH='
  def covers22: (. == "22") or (test("^[0-9]+-[0-9]+$") and ((split("-")[0]|tonumber) <= 22) and ((split("-")[1]|tonumber) >= 22));
  def allows_ssh: any(.allowed[]?; ((.IPProtocol == "tcp") or (.IPProtocol == "all")) and ((.ports == null) or (.ports | length == 0) or any(.ports[]; covers22)));
'
if gread FW_JSON compute firewall-rules list; then
  ssh_rules="$(jq -c "$JQ_ALLOWS_SSH"' [.[] | select(.direction == "INGRESS") | select(allows_ssh)]' <<<"$FW_JSON")"
  n="$(jq 'length' <<<"$ssh_rules")"
  if [[ "$n" -eq 1 ]]; then
    r_name="$(jq -r '.[0].name' <<<"$ssh_rules")"
    r_src="$(jq -c '.[0].sourceRanges // []' <<<"$ssh_rules")"
    r_sa="$(jq -c '.[0].targetServiceAccounts // []' <<<"$ssh_rules")"
    r_tags="$(jq -c '.[0].targetTags // []' <<<"$ssh_rules")"
    r_net="$(jq -r '.[0].network | split("/") | last' <<<"$ssh_rules")"
    if [[ "$r_name" == "$FW_NAME" && "$r_src" == "[\"$IAP_RANGE\"]" && "$r_sa" == "[\"$SA_EMAIL\"]" && "$r_tags" == "[]" && "$r_net" == "$NETWORK" ]]; then
      pass AC2 "exactly 1 INGRESS rule allows tcp:22: $r_name sources=$r_src targetServiceAccounts=$r_sa network=$r_net"
    else
      fail AC2 "tcp:22 rule mismatch: name=$r_name sources=$r_src targetServiceAccounts=$r_sa targetTags=$r_tags network=$r_net (expected $FW_NAME [\"$IAP_RANGE\"] [\"$SA_EMAIL\"] on $NETWORK)"
    fi
  else
    fail AC2 "$n INGRESS rules allow tcp:22 project-wide (expected exactly 1): $(jq -c '[.[].name]' <<<"$ssh_rules")"
  fi

  open_rules="$(jq -c '[.[] | select(.direction == "INGRESS") | select(any(.sourceRanges[]?; . == "0.0.0.0/0" or . == "::/0")) | .name]' <<<"$FW_JSON")"
  n="$(jq 'length' <<<"$open_rules")"
  if [[ "$n" -eq 0 ]]; then
    pass AC2 "0 INGRESS rules with an any-IP source (0.0.0.0/0 or ::/0)"
  else
    fail AC2 "$n INGRESS rules allow an any-IP source: $open_rules"
    info "HINT: if these are default-allow-* rules, run the default-network cleanup in infra/README.md (Pre-apply checks, step 2)."
  fi
else
  fail AC2 "firewall rules could not be read back"
fi

# --- Router + Cloud NAT (NAT in scope by decision: exactly 1)
if gread ROUTERS_JSON compute routers list; then
  on_net="$(jq -c --arg n "$NETWORK" '[.[] | select((.network | split("/") | last) == $n)]' <<<"$ROUTERS_JSON")"
  n_router="$(jq --arg r "$ROUTER_NAME" '[.[] | select(.name == $r)] | length' <<<"$on_net")"
  n_nat_total="$(jq '[.[].nats[]?] | length' <<<"$ROUTERS_JSON")"
  if [[ "$n_router" -eq 1 ]]; then
    pass AC2 "exactly 1 router $ROUTER_NAME on $NETWORK"
  else
    fail AC2 "$n_router routers named $ROUTER_NAME on $NETWORK (expected exactly 1)"
  fi
  if gread NATS_JSON compute routers nats list --router="$ROUTER_NAME" --region="$REGION"; then
    n_nat="$(jq 'length' <<<"$NATS_JSON")"
    nat_name="$(jq -r '.[0].name // ""' <<<"$NATS_JSON")"
    if [[ "$n_nat" -eq 1 && "$nat_name" == "$NAT_NAME" && "$n_nat_total" -eq 1 ]]; then
      pass AC2 "exactly 1 Cloud NAT gateway ($NAT_NAME on $ROUTER_NAME; project-wide NAT count=$n_nat_total)"
    else
      fail AC2 "Cloud NAT count mismatch: $n_nat on $ROUTER_NAME (first=$nat_name), project-wide=$n_nat_total (expected exactly 1, $NAT_NAME)"
    fi
  else
    fail AC2 "NATs on router $ROUTER_NAME could not be read back"
  fi
else
  fail AC2 "routers could not be read back"
fi

# ================================================================= AC3
section "AC3 - bastion reachable only through IAP, least privilege"

# --- No external IP
if gread VM_JSON compute instances describe "$BASTION_NAME" --zone="$ZONE"; then
  n_ac="$(jq '[.networkInterfaces[]?.accessConfigs[]?] | length' <<<"$VM_JSON")"
  n_ac6="$(jq '[.networkInterfaces[]?.ipv6AccessConfigs[]?] | length' <<<"$VM_JSON")"
  if [[ "$n_ac" -eq 0 && "$n_ac6" -eq 0 ]]; then
    pass AC3 "bastion $BASTION_NAME has 0 accessConfigs (no external IP)"
  else
    fail AC3 "bastion $BASTION_NAME has $n_ac accessConfigs / $n_ac6 ipv6AccessConfigs (expected 0)"
  fi
  vm_sa="$(jq -r '[.serviceAccounts[]?.email] | join(",")' <<<"$VM_JSON")"
  if [[ "$vm_sa" == "$SA_EMAIL" ]]; then
    pass AC3 "bastion runs as $SA_EMAIL"
  else
    fail AC3 "bastion service account is '${vm_sa:-<none>}' (expected $SA_EMAIL)"
  fi
else
  fail AC3 "bastion $BASTION_NAME could not be read back"
fi

# --- SA project roles
if gread POLICY_JSON projects get-iam-policy "$PROJECT"; then
  roles="$(jq -c --arg m "serviceAccount:$SA_EMAIL" '[.bindings[]? | select(any(.members[]?; . == $m)) | .role] | unique' <<<"$POLICY_JSON")"
  if [[ "$roles" == "[\"$EXPECTED_SA_ROLE\"]" ]]; then
    pass AC3 "bastion SA holds exactly 1 project role: $EXPECTED_SA_ROLE"
  else
    fail AC3 "bastion SA project roles = $roles (expected exactly [\"$EXPECTED_SA_ROLE\"])"
  fi
else
  fail AC3 "project IAM policy could not be read back"
fi

# --- SA user-managed keys
if gread KEYS_JSON iam service-accounts keys list --iam-account="$SA_EMAIL" --managed-by=user; then
  n="$(jq 'length' <<<"$KEYS_JSON")"
  if [[ "$n" -eq 0 ]]; then
    pass AC3 "bastion SA has 0 user-managed keys"
  else
    fail AC3 "bastion SA has $n user-managed keys (expected 0)"
  fi
else
  fail AC3 "user-managed keys of $SA_EMAIL could not be read back"
fi

# --- IAP SSH helpers
# iap_ssh <config> <remote command>  -> stdout+stderr in $TMPD/ssh.out, returns ssh rc
iap_ssh() {
  local cfg="$1" cmd="$2"
  CLOUDSDK_ACTIVE_CONFIG_NAME="$cfg" gcloud compute ssh "$BASTION_NAME" \
    --project "$PROJECT" --zone "$ZONE" --tunnel-through-iap --quiet \
    --strict-host-key-checking=no \
    --command "$cmd" -- -o ConnectTimeout=30 -o BatchMode=yes > "$TMPD/ssh.out" 2>&1
}

# --- Authorised tunnel: psql 16.x
if [[ -z "$OP_CONFIG" ]]; then
  fail AC3 "authorised IAP tunnel not tested: missing input --operator-config (a gcloud configuration of a principal in operator_members)"
else
  ok=0
  for i in $(seq 1 "$TUNNEL_ATTEMPTS"); do
    if iap_ssh "$OP_CONFIG" "psql --version" && grep -Eq 'psql \(PostgreSQL\) 16\.' "$TMPD/ssh.out"; then
      ok=1; break
    fi
    info "attempt $i/$TUNNEL_ATTEMPTS failed: $(tail -3 "$TMPD/ssh.out" | tr '\n' ' ')"
    [[ $i -lt $TUNNEL_ATTEMPTS ]] && sleep "$TUNNEL_BACKOFF"
  done
  if [[ $ok -eq 1 ]]; then
    pass AC3 "authorised IAP tunnel (config $OP_CONFIG) opened SSH: $(grep -Eo 'psql \(PostgreSQL\) 16\.[0-9.]+' "$TMPD/ssh.out" | head -1)"
  else
    fail AC3 "authorised IAP tunnel (config $OP_CONFIG) did not return psql 16.x after $TUNNEL_ATTEMPTS attempts (if SSH worked but psql is missing, re-run: sudo google_metadata_script_runner startup)"
  fi
fi

# --- Unauthorised tunnel: must be denied
if [[ -z "$UNAUTH_CONFIG" ]]; then
  fail AC3 "unauthorised IAP tunnel not tested: missing input --unauth-config (a gcloud configuration of a principal WITHOUT roles/iap.tunnelResourceAccessor)"
else
  denied=0
  for i in $(seq 1 "$TUNNEL_ATTEMPTS"); do
    if iap_ssh "$UNAUTH_CONFIG" "true"; then
      info "attempt $i/$TUNNEL_ATTEMPTS: tunnel unexpectedly SUCCEEDED"
    elif grep -Eiq '4033|permission|denied|not authorized' "$TMPD/ssh.out"; then
      denied=1; break
    else
      info "attempt $i/$TUNNEL_ATTEMPTS failed without a permission error: $(tail -3 "$TMPD/ssh.out" | tr '\n' ' ')"
    fi
    [[ $i -lt $TUNNEL_ATTEMPTS ]] && sleep "$TUNNEL_BACKOFF"
  done
  if [[ $denied -eq 1 ]]; then
    pass AC3 "unauthorised IAP tunnel (config $UNAUTH_CONFIG) denied: $(grep -Eio '.{0,60}(4033|permission|denied|not authorized).{0,40}' "$TMPD/ssh.out" | head -1)"
  else
    fail AC3 "unauthorised IAP tunnel (config $UNAUTH_CONFIG) was not denied with 4033/permission-denied after $TUNNEL_ATTEMPTS attempts"
  fi
fi

# --- Private Google Access to Secret Manager from the bastion
# The bastion SA holds only secretAccessor, which lacks secretmanager.secrets.list,
# so the list call answers 200 (if the operator granted list elsewhere) or 403
# PERMISSION_DENIED from the Secret Manager API itself. Either proves the API
# resolved and responded over Private Google Access; 000 / 5xx / anything else fails.
if [[ -z "$OP_CONFIG" ]]; then
  fail AC3 "Private Google Access not tested: missing input --operator-config"
else
  PGA_CMD='set -u
echo "GETENT=$(getent hosts secretmanager.googleapis.com | head -1)"
EXT=$(curl -s -o /dev/null -w "%{http_code}" -H "Metadata-Flavor: Google" "http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip")
echo "EXTIP_HTTP=$EXT"
TOKEN=$(gcloud auth print-access-token 2>/dev/null || curl -s -H "Metadata-Flavor: Google" "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token" | sed -n "s/.*\"access_token\":\"\([^\"]*\)\".*/\1/p")
CODE=$(curl -s -o /tmp/sm.json -w "%{http_code}" --max-time 20 -H "Authorization: Bearer $TOKEN" "https://secretmanager.googleapis.com/v1/projects/'"$PROJECT"'/secrets")
echo "SM_HTTP=$CODE"
echo "SM_BODY=$(head -c 200 /tmp/sm.json | tr "\n" " ")"'
  ok=0
  for i in $(seq 1 "$TUNNEL_ATTEMPTS"); do
    if iap_ssh "$OP_CONFIG" "$PGA_CMD" && grep -q '^SM_HTTP=' "$TMPD/ssh.out"; then
      ok=1; break
    fi
    info "attempt $i/$TUNNEL_ATTEMPTS failed: $(tail -3 "$TMPD/ssh.out" | tr '\n' ' ')"
    [[ $i -lt $TUNNEL_ATTEMPTS ]] && sleep "$TUNNEL_BACKOFF"
  done
  if [[ $ok -eq 1 ]]; then
    getent_line="$(sed -n 's/^GETENT=//p' "$TMPD/ssh.out" | head -1)"
    ext_http="$(sed -n 's/^EXTIP_HTTP=//p' "$TMPD/ssh.out" | head -1)"
    sm_http="$(sed -n 's/^SM_HTTP=//p' "$TMPD/ssh.out" | head -1)"
    sm_body="$(sed -n 's/^SM_BODY=//p' "$TMPD/ssh.out" | head -1)"
    if [[ -n "$getent_line" ]]; then
      pass AC3 "secretmanager.googleapis.com resolves on the bastion: $getent_line"
    else
      fail AC3 "secretmanager.googleapis.com does not resolve on the bastion"
    fi
    if [[ "$ext_http" == "404" ]]; then
      pass AC3 "bastion metadata reports no access config (no external IP), HTTP $ext_http"
    else
      fail AC3 "bastion metadata access-configs query returned HTTP $ext_http (expected 404 = no external IP)"
    fi
    if [[ "$sm_http" == "200" ]]; then
      pass AC3 "Secret Manager API list secrets returned HTTP 200 over Private Google Access"
    elif [[ "$sm_http" == "403" ]] && grep -q 'PERMISSION_DENIED' <<<"$sm_body"; then
      pass AC3 "Secret Manager API responded over Private Google Access (HTTP 403 PERMISSION_DENIED: secretAccessor has no secrets.list - least privilege as designed)"
    else
      fail AC3 "Secret Manager API call returned HTTP $sm_http: $sm_body"
    fi
  else
    fail AC3 "could not run the Private Google Access probe over IAP SSH after $TUNNEL_ATTEMPTS attempts"
  fi
fi

# ================================================================= summary
echo
echo "SUMMARY: $PASS_COUNT passed, $FAIL_COUNT failed"
echo "Evidence log: $LOG"
if [[ $FAIL_COUNT -gt 0 ]]; then
  exit 1
fi
exit 0
