#!/usr/bin/env bash
# Bastion startup script (rendered with templatefile; literal $${ is escaped).
# Idempotent: safe to re-run with `sudo google_metadata_script_runner startup`.
set -euo pipefail

write_profile() {
  cat > /etc/profile.d/orders.sh <<'PROFILE'
export PGDATABASE=orders
export PGSSLMODE=require
PROFILE
  chmod 0644 /etc/profile.d/orders.sh
}

if command -v psql >/dev/null 2>&1 && psql --version | grep -Eq ' 16(\.|$)'; then
  echo "psql 16 already installed: $(psql --version)"
  write_profile
  exit 0
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl ca-certificates gnupg

install -d -m 0755 /usr/share/keyrings
curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
  | gpg --dearmor --yes -o /usr/share/keyrings/pgdg.gpg
chmod 0644 /usr/share/keyrings/pgdg.gpg

CODENAME="$(. /etc/os-release && echo "$${VERSION_CODENAME:-bookworm}")"
echo "deb [signed-by=/usr/share/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt $${CODENAME}-pgdg main" \
  > /etc/apt/sources.list.d/pgdg.list

apt-get update -y
apt-get install -y postgresql-client-16 jq

write_profile
echo "installed: $(psql --version)"
