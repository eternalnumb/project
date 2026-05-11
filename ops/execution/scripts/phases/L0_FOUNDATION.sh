#!/usr/bin/env bash
# phases/L0_FOUNDATION.sh
# Verify host prerequisites already laid down by bootstrap.sh.
# Idempotent. No service brought up here.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L0_FOUNDATION ==="

# 1. docker & compose
require_cmd docker
require_cmd jq
docker info >/dev/null || die "docker daemon not running"
docker compose version >/dev/null || die "docker compose plugin missing"
checkpoint_record L0_FOUNDATION docker-installed passed "$(docker --version)"

# 2. aiteam root + env file present
[[ -d "$AITEAM_ROOT"      ]] || die "$AITEAM_ROOT missing — rerun bootstrap.sh"
[[ -f "$AITEAM_ENV_FILE"  ]] || die "$AITEAM_ENV_FILE missing — rerun bootstrap.sh"
checkpoint_record L0_FOUNDATION aiteam-root-ready passed "$AITEAM_ROOT"

# 3. docker networks
for net in aiteam_internal aiteam_edge; do
  docker network inspect "$net" >/dev/null 2>&1 || die "network missing: $net (rerun bootstrap.sh)"
done
checkpoint_record L0_FOUNDATION networks-ready passed "aiteam_internal,aiteam_edge"

# 4. minimum host capacity sanity check (warn-only)
cores="$(nproc)"
mem_gb="$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo)"
disk_gb="$(df -BG --output=avail / | tail -1 | tr -d 'G ' )"
log_info "host capacity: cores=$cores mem=${mem_gb}G disk=${disk_gb}G"
if (( cores < 4 ))    ; then log_warn "<4 cores; L4+ will be tight"; fi
if (( mem_gb < 16 ))  ; then log_warn "<16G RAM; embedding service may OOM"; fi
if (( disk_gb < 40 )) ; then log_warn "<40G free; vector store + images will fill it"; fi
checkpoint_record L0_FOUNDATION host-capacity passed "cores=$cores mem=${mem_gb}G disk=${disk_gb}G"

# 5. mark service "docker" active (everything downstream needs it)
state_add_service docker

# 6. snapshot baseline (no DB yet, just record a state marker)
checkpoint_snapshot "baseline-$(now_compact)" || true

log_ok "L0_FOUNDATION phase script complete"
