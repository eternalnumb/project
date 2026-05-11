#!/usr/bin/env bash
# validators/L7_PRODUCTION_HARDENING.sh
# Pass iff:
#  - Prometheus, Grafana, Loki, Langfuse containers are running
#  - Cron snapshot is installed
#  - Rollback drill checkpoint exists
#  - PHASE_STATE.json marks rollback_available=true

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

fail=0
check_running() {
  local name="$1"
  if docker ps --format '{{.Names}}' | grep -q "^${name}$"; then
    log_ok "PASS: $name running"
  else
    log_error "FAIL: $name not running"
    fail=1
  fi
}
check_running aiteam-prometheus
check_running aiteam-grafana
check_running aiteam-loki
check_running aiteam-langfuse

if crontab -l 2>/dev/null | grep -q snapshot.sh; then
  log_ok "PASS: snapshot cron installed"
else
  log_error "FAIL: snapshot cron missing"
  fail=1
fi

if ls "${CHECKPOINT_DIR}/L7_PRODUCTION_HARDENING/rollback-drill.json" >/dev/null 2>&1; then
  status="$(jq -r '.status' "${CHECKPOINT_DIR}/L7_PRODUCTION_HARDENING/rollback-drill.json")"
  if [[ "$status" == "passed" ]]; then
    log_ok "PASS: rollback drill recorded as passed"
  else
    log_error "FAIL: rollback drill status=$status"
    fail=1
  fi
else
  log_error "FAIL: rollback drill checkpoint missing"
  fail=1
fi

if [[ "$(state_read .rollback_available)" == "true" ]]; then
  log_ok "PASS: state.rollback_available=true"
else
  log_error "FAIL: state.rollback_available != true"
  fail=1
fi

(( fail == 0 )) || exit 2
log_ok "L7_PRODUCTION_HARDENING validator PASSED"
