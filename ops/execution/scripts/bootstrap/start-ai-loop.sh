#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/start-ai-loop.sh
# Run the full autonomous loop until DONE, budget exhaustion, rollback,
# or the human gate (L6 blocked_on_human).
#
# Modes:
#   ./start-ai-loop.sh                  # foreground, until done or block
#   ./start-ai-loop.sh --safe           # set AITEAM_SAFE_MODE=true in env first
#   ./start-ai-loop.sh --background     # nohup; logs to logs/runner-detached-<ts>.log
#   ./start-ai-loop.sh --tail           # tail the latest detached run
#
# Idempotent. Re-running just resumes the loop where it stopped.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "start-ai-loop.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

SAFE=0
BG=0
TAIL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --safe)        SAFE=1; shift ;;
    --background)  BG=1; shift ;;
    --tail)        TAIL=1; shift ;;
    -h|--help)     sed -n '2,14p' "$0"; exit 0 ;;
    *) die "unknown arg: $1" ;;
  esac
done

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-loop)}"
export ACTIVE_LOG_FILE
log_info "==== start-ai-loop.sh (SAFE=$SAFE BG=$BG TAIL=$TAIL) ===="

if [[ "$TAIL" == "1" ]]; then
  latest="$(ls -1t "${LOG_DIR}"/runner-detached-*.log 2>/dev/null | head -1 || true)"
  [[ -z "$latest" ]] && die "no detached runner log found"
  log_info "tailing $latest (Ctrl-C to stop)"
  exec tail -f "$latest"
fi

if [[ "$SAFE" == "1" ]]; then
  [[ -f "$AITEAM_ENV_FILE" ]] || die "$AITEAM_ENV_FILE missing — run init-state.sh first"
  # Flip the flag in .env (idempotent).
  if grep -qE '^AITEAM_SAFE_MODE=' "$AITEAM_ENV_FILE"; then
    sed -i 's/^AITEAM_SAFE_MODE=.*/AITEAM_SAFE_MODE=true/' "$AITEAM_ENV_FILE"
  else
    echo 'AITEAM_SAFE_MODE=true' >> "$AITEAM_ENV_FILE"
  fi
  log_warn "[OK] AITEAM_SAFE_MODE=true persisted to $AITEAM_ENV_FILE"
fi

# Make sure the docker daemon is up (otherwise the loop will spin uselessly).
if ! docker info >/dev/null 2>&1; then
  if ! ${SUDO:-sudo} docker info >/dev/null 2>&1; then
    die "docker daemon unreachable — run scripts/bootstrap/setup-docker.sh"
  fi
fi
log_ok "[OK] docker daemon reachable"

if [[ "$BG" == "1" ]]; then
  detached_log="${LOG_DIR}/runner-detached-$(now_compact).log"
  log_info "starting phase-runner.sh --loop in background → $detached_log"
  nohup setsid "${EXEC_ROOT}/scripts/phase-runner.sh" --loop \
    >"$detached_log" 2>&1 < /dev/null &
  echo $! > "${LOG_DIR}/runner-detached.pid"
  log_ok "[OK] detached pid=$(cat "${LOG_DIR}/runner-detached.pid"). Use '$0 --tail' to follow."
  exit 0
fi

log_info "starting phase-runner.sh --loop (foreground)"
rc=0
"${EXEC_ROOT}/scripts/phase-runner.sh" --loop || rc=$?

case "$rc" in
  0)   log_ok    "[OK] loop completed naturally" ;;
  10)  log_ok    "[OK] all phases complete" ;;
  11)  log_warn  "[BLOCKED] budget exceeded — raise caps or wait for reset" ;;
  30)  log_warn  "[BLOCKED] rolled back — review summaries/ and logs/" ;;
  *)   log_error "[FAIL] loop exited with rc=$rc" ;;
esac

# Final status snapshot
"${EXEC_ROOT}/scripts/progress-tracker.py" --write-md >/dev/null 2>&1 || true
state_compact="$(jq -c '{current_phase, current_phase_status, completed_phases, retry, operator}' "$STATE_FILE")"
log_info "FINAL: $state_compact"
exit "$rc"
