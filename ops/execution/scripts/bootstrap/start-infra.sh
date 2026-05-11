#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/start-infra.sh
# Bring up the data plane only (L0 + L1 + L2 + L3), then stop before the
# multi-agent phase. Useful to "warm" a host so the orchestrator has
# Postgres/Redis/Qdrant/TEI/LiteLLM/OpenHands available without yet kicking
# off any autonomous epic.
#
# Internally this drives phase-runner.sh and stops once we hit
# current_phase == L4_MULTI_AGENT (i.e., L3 just completed).

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "start-infra.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-infra)}"
export ACTIVE_LOG_FILE

log_info "==== start-infra.sh ===="

STOP_AT="${STOP_AT:-L4_MULTI_AGENT}"
MAX_LAPS="${MAX_LAPS:-8}"

lap=0
while (( lap < MAX_LAPS )); do
  cur="$(state_read .current_phase)"
  log_info "lap $lap: current_phase=$cur (will stop when current_phase=$STOP_AT)"
  if [[ "$cur" == "$STOP_AT" || "$cur" == "DONE" ]]; then
    log_ok "[OK] reached stop point: $cur"
    break
  fi
  rc=0
  "${EXEC_ROOT}/scripts/phase-runner.sh" || rc=$?
  case "$rc" in
    0|20)  log_info "phase-runner rc=$rc (advanced or retrying)" ;;
    10)    log_ok "[OK] all phases complete"; break ;;
    11)    log_error "[FAIL] budget exceeded"; exit 11 ;;
    30)    log_error "[FAIL] rolled back; aborting infra bring-up"; exit 30 ;;
    *)     log_error "[FAIL] unexpected phase-runner rc=$rc"; exit "$rc" ;;
  esac
  lap=$((lap + 1))
done

if (( lap >= MAX_LAPS )); then
  log_error "[FAIL] did not reach $STOP_AT after $MAX_LAPS laps"
  exit 12
fi

log_ok "start-infra.sh complete (current_phase=$(state_read .current_phase))"
