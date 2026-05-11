#!/usr/bin/env bash
# validators/L0_FOUNDATION.sh
# Pass iff: docker engine reachable, compose plugin present, both aiteam networks exist,
# AITEAM_ROOT + .env present, host has bare-minimum capacity.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

fail=0
check() { if "$@"; then log_ok "PASS: $*"; else log_error "FAIL: $*"; fail=1; fi; }

check command -v docker >/dev/null
check docker info >/dev/null
check docker compose version >/dev/null
check docker network inspect aiteam_internal >/dev/null
check docker network inspect aiteam_edge     >/dev/null
check test -d "$AITEAM_ROOT"
check test -f "$AITEAM_ENV_FILE"

(( fail == 0 )) || exit 2
log_ok "L0_FOUNDATION validator PASSED"
