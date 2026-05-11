#!/usr/bin/env bash
# ops/execution/scripts/validate-phase.sh
# Standalone validator. Runs the validator for the current (or a specified) phase.
#
# Exit codes:
#   0  all checkpoints passed
#   2  at least one checkpoint failed
#   3  validator script missing / unknown phase

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/lib/common.sh"

PHASE="${1:-$(state_read .current_phase)}"
is_known_phase "$PHASE" || { log_error "unknown phase: $PHASE"; exit 3; }
[[ "$PHASE" == "DONE" ]] && { log_ok "All phases done. nothing to validate."; exit 0; }

VAL="${VALIDATORS_DIR}/${PHASE}.sh"
[[ -x "$VAL" ]] || { log_error "validator not found: $VAL"; exit 3; }

ACTIVE_LOG_FILE="$(open_phase_log "validate-${PHASE}")"
export ACTIVE_LOG_FILE

log_info "validating phase=$PHASE  (log: $ACTIVE_LOG_FILE)"
if "$VAL"; then
  log_ok "phase $PHASE validation PASSED"
  exit 0
else
  rc=$?
  log_error "phase $PHASE validation FAILED rc=$rc"
  exit 2
fi
