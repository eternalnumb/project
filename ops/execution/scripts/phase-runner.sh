#!/usr/bin/env bash
# ops/execution/scripts/phase-runner.sh
# The autonomous loop. Reads PHASE_STATE.json, runs the right phase,
# validates, advances or rolls back.
#
# Modes:
#   ./phase-runner.sh                  # run ONE phase, exit
#   ./phase-runner.sh --loop           # run phases until DONE / failure / human gate
#   ./phase-runner.sh --phase L3_SINGLE_AGENT   # force a specific phase (debug)
#   ./phase-runner.sh --dry-run        # show what would run; no side effects

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

MODE=once
FORCE_PHASE=""
DRY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --loop)     MODE=loop; shift ;;
    --phase)    FORCE_PHASE="$2"; shift 2 ;;
    --dry-run)  DRY=1; shift ;;
    -h|--help)
      sed -n '2,12p' "$0"; exit 0 ;;
    *) die "Unknown arg: $1" ;;
  esac
done

run_one_phase() {
  local phase
  phase="${FORCE_PHASE:-$(state_read .current_phase)}"
  FORCE_PHASE=""  # only honour once even in loop mode

  if [[ "$phase" == "DONE" ]]; then
    log_ok "All phases complete. Nothing to do."
    return 10  # sentinel: stop the loop
  fi

  is_known_phase "$phase" || die "Bad phase id in state: $phase"

  local phase_script="${PHASES_DIR}/${phase}.sh"
  local validator="${VALIDATORS_DIR}/${phase}.sh"
  [[ -x "$phase_script" ]] || die "Missing or non-executable phase script: $phase_script"
  [[ -x "$validator"    ]] || die "Missing or non-executable validator: $validator"

  ACTIVE_LOG_FILE="$(open_phase_log "$phase")"
  export ACTIVE_LOG_FILE

  log_info "==== running phase $phase ===="
  log_info "log file: $ACTIVE_LOG_FILE"
  log_info "dry-run:  $DRY"

  if [[ "$DRY" == "1" ]]; then
    log_info "[dry] would invoke: $phase_script"
    log_info "[dry] would invoke: $validator"
    return 0
  fi

  # Budget guard before doing work.
  if state_budget_exceeded; then
    log_error "Budget exceeded. Aborting. Edit budgets in state file or wait for reset."
    state_set_next_action "Budget exceeded for $phase. Review summaries/ and decide: raise cap, abort, or roll back."
    return 11
  fi

  state_set_current_phase "$phase" running

  # Take a snapshot before any phase past L0 so rollback always has something to go to.
  local snap_tag=""
  if [[ "$phase" != "L0_FOUNDATION" ]]; then
    snap_tag="$(checkpoint_snapshot "pre-${phase}-$(now_compact)" || true)"
    log_info "pre-phase snapshot tag: $snap_tag"
  fi

  local t0 phase_rc=0 val_rc=0
  t0="$(date +%s)"

  if ! "$phase_script"; then
    phase_rc=$?
    log_error "phase script returned $phase_rc"
  fi

  if [[ $phase_rc -eq 0 ]]; then
    if ! "$validator"; then
      val_rc=$?
      log_error "validator returned $val_rc"
    fi
  fi

  local t1 dt
  t1="$(date +%s)"; dt=$(( (t1 - t0 + 59) / 60 ))
  state_increment_budget "$dt" 0   # USD increment is reported by phase scripts themselves

  if [[ $phase_rc -eq 0 && $val_rc -eq 0 ]]; then
    state_mark_phase_completed "$phase"
    local nxt; nxt="$(next_phase_of "$phase")"
    state_set_current_phase "$nxt" not_started
    state_set_next_action "Next phase: $nxt. Run scripts/phase-runner.sh."
    log_ok "phase $phase validated and committed. next: $nxt"
    return 0
  fi

  # Failure path -------------------------------------------------------
  local reason
  if [[ $phase_rc -ne 0 ]]; then reason="phase_script_rc=$phase_rc"
  else                            reason="validator_rc=$val_rc"; fi
  state_record_failure "$phase" "$reason"
  log_error "phase $phase FAILED ($reason)"

  local attempts max
  attempts="$(state_read .retry.attempts)"
  max="$(state_read .retry.max_attempts)"
  if (( attempts < max )); then
    local backoff; backoff="$(state_read .retry.backoff_seconds)"
    log_warn "retry $attempts/$max — sleeping ${backoff}s then will retry."
    state_set_next_action "Retry $attempts/$max of $phase after ${backoff}s backoff."
    sleep "$backoff"
    return 20   # retry
  fi

  log_error "max retries reached for $phase. Triggering rollback."
  state_set_next_action "MAX RETRIES on $phase. Review logs/${phase}/, fix root cause, then ./scripts/rollback.sh && ./scripts/phase-runner.sh."
  "${SCRIPT_DIR}/rollback.sh" --auto || log_error "rollback.sh failed; human intervention required"
  return 30
}

if [[ "$MODE" == "once" ]]; then
  run_one_phase || exit $?
  exit 0
fi

# loop mode --------------------------------------------------------------
while :; do
  rc=0
  run_one_phase || rc=$?
  case "$rc" in
    0)      continue ;;          # advance
    10)     break ;;             # DONE
    11)     break ;;             # budget
    20)     continue ;;          # retry
    30)     break ;;             # rolled back, stop and let human act
    *)      log_error "unexpected rc=$rc from run_one_phase; stopping."; break ;;
  esac
done
