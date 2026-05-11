#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/setup-networks.sh
# Create the two docker networks the AI stack expects:
#   aiteam_internal — service-to-service traffic, internal:true except for the
#                     proxy
#   aiteam_edge     — only the reverse proxy lives here
# Idempotent. Re-running is a no-op.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "setup-networks.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

require_root_or_sudo

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-networks)}"
export ACTIVE_LOG_FILE

log_info "==== setup-networks.sh ===="

DOCKER="docker"
# If user isn't in docker group yet but ran with sudo, use sudo
if ! docker info >/dev/null 2>&1; then
  DOCKER="$SUDO docker"
fi

ensure_network() {
  local name="$1" extra="$2"
  if $DOCKER network inspect "$name" >/dev/null 2>&1; then
    log_info "[OK] network $name already exists"
    return 0
  fi
  log_step "creating network $name ($extra)"
  # shellcheck disable=SC2086
  $DOCKER network create $extra "$name"                     >>"$ACTIVE_LOG_FILE" 2>&1
  log_ok "[OK] network $name created"
}

# internal: not auto-attached to host bridge, used by every service.
ensure_network aiteam_internal "--driver bridge --attachable"

# edge: where the reverse proxy (Traefik / Nginx) joins to face the public.
ensure_network aiteam_edge     "--driver bridge --attachable"

# Verify both are actually usable.
for net in aiteam_internal aiteam_edge; do
  $DOCKER network inspect "$net" >/dev/null \
    || die "network $net not inspectable after create — daemon issue"
done

log_ok "setup-networks.sh complete: aiteam_internal + aiteam_edge ready"
