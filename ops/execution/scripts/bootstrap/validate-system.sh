#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/validate-system.sh
# Full system health + state snapshot. Non-mutating. Safe to run any time.
#
# Outputs (in this order):
#   1. PHASE_STATE summary
#   2. docker overview (containers, networks)
#   3. healthcheck.sh JSON
#   4. validator for current phase (if any work was done in it)
#   5. progress-tracker text
#
# Exits 0 if everything looks healthy AND the current phase validator
# succeeds (or the phase has not started yet); non-zero otherwise.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "validate-system.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-validate)}"
export ACTIVE_LOG_FILE

log_info "==== validate-system.sh ===="

overall=0

# 1. state summary
log_info "--- 1. PHASE_STATE ---"
state_compact="$(jq -c '{current_phase, current_phase_status, completed_phases, failed_phases: (.failed_phases | length), retry, budgets, operator, rollback_available}' "$STATE_FILE")"
echo "$state_compact" | tee -a "$ACTIVE_LOG_FILE"

# 2. docker overview
log_info "--- 2. docker overview ---"
if docker info >/dev/null 2>&1; then
  docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' | tee -a "$ACTIVE_LOG_FILE"
  echo "" | tee -a "$ACTIVE_LOG_FILE"
  docker network ls --filter name=aiteam --format 'table {{.Name}}\t{{.Driver}}\t{{.Scope}}' \
    | tee -a "$ACTIVE_LOG_FILE"
else
  log_warn "[WARN] docker daemon not reachable from this shell (group not active?)"
  overall=1
fi

# 3. healthcheck
log_info "--- 3. healthcheck.sh ---"
health_json="$("${EXEC_ROOT}/scripts/healthcheck.sh" 2>>"$ACTIVE_LOG_FILE" || true)"
echo "$health_json" | jq . 2>/dev/null | tee -a "$ACTIVE_LOG_FILE" || echo "$health_json"
health_rc=0
echo "$health_json" | jq -e '.overall_rc == 0' >/dev/null 2>&1 || health_rc=1
if [[ $health_rc -eq 0 ]]; then
  log_ok "[OK] healthcheck.overall_rc == 0"
else
  log_warn "[WARN] healthcheck reports degraded services"
  overall=1
fi

# 4. current-phase validator (only if the phase has progressed beyond 'not_started')
cur="$(state_read .current_phase)"
status="$(state_read .current_phase_status)"
log_info "--- 4. validator for $cur (status=$status) ---"
if [[ "$cur" == "DONE" ]]; then
  log_ok "[OK] DONE — nothing to validate"
elif [[ "$status" == "not_started" ]]; then
  log_info "phase not started yet — skipping validator"
else
  validator="${VALIDATORS_DIR}/${cur}.sh"
  if [[ -x "$validator" ]]; then
    if "$validator"; then
      log_ok "[OK] validator $cur passed"
    else
      log_error "[FAIL] validator $cur failed"
      overall=2
    fi
  else
    log_warn "[WARN] no validator at $validator"
    overall=1
  fi
fi

# 5. progress
log_info "--- 5. progress ---"
"${EXEC_ROOT}/scripts/progress-tracker.py" || true

if (( overall == 0 )); then
  log_ok "validate-system.sh PASSED"
else
  log_error "validate-system.sh found problems (rc=$overall)"
fi
exit "$overall"
