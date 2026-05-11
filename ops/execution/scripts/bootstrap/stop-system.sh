#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/stop-system.sh
# Gracefully stop the AI infrastructure.
#
# Default: stop containers, keep volumes and state.
# Flags:
#   --remove-volumes   ALSO drop named volumes (DESTRUCTIVE; needs confirmation)
#   --kill-loop        Kill any detached phase-runner started by start-ai-loop.sh --background
#   --force            Skip confirmations
#
# After this script:
#   - All aiteam containers are stopped
#   - PHASE_STATE.json gains a known_issue noting "system was stopped manually"
#   - No data is lost unless --remove-volumes was passed

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "stop-system.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-stop)}"
export ACTIVE_LOG_FILE

REMOVE_VOLS=0
KILL_LOOP=0
FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --remove-volumes) REMOVE_VOLS=1; shift ;;
    --kill-loop)      KILL_LOOP=1; shift ;;
    --force)          FORCE=1; shift ;;
    -h|--help)        sed -n '2,16p' "$0"; exit 0 ;;
    *) die "unknown arg: $1" ;;
  esac
done

confirm() {
  local prompt="$1"
  [[ "$FORCE" == "1" ]] && return 0
  read -rp "$prompt (type 'yes' to confirm): " a
  [[ "$a" == "yes" ]]
}

log_info "==== stop-system.sh (REMOVE_VOLS=$REMOVE_VOLS KILL_LOOP=$KILL_LOOP FORCE=$FORCE) ===="

# 1. kill detached phase-runner if requested or present
PIDFILE="${LOG_DIR}/runner-detached.pid"
if [[ -f "$PIDFILE" ]]; then
  pid="$(cat "$PIDFILE")"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    if [[ "$KILL_LOOP" == "1" ]]; then
      log_warn "killing detached runner pid=$pid"
      kill -- -"$pid" 2>/dev/null || kill "$pid" || true
      sleep 1
    else
      log_warn "[WARN] detached runner pid=$pid still alive. Use --kill-loop to terminate."
    fi
  fi
  [[ "$KILL_LOOP" == "1" ]] && rm -f "$PIDFILE"
fi

# 2. compose down for every compose file
COMPOSE_DIR="${AITEAM_ROOT}/ops/compose"
shopt -s nullglob
files=( "$COMPOSE_DIR"/*.yml )
shopt -u nullglob
if (( ${#files[@]} == 0 )); then
  log_info "no compose files under $COMPOSE_DIR — nothing to stop"
else
  for f in "${files[@]}"; do
    log_step "docker compose -f $f down"
    if [[ "$REMOVE_VOLS" == "1" ]]; then
      if ! confirm "REMOVE volumes for $f?"; then
        log_info "(skipping volume removal for $f)"
        docker compose -f "$f" down                          >>"$ACTIVE_LOG_FILE" 2>&1 || true
      else
        docker compose -f "$f" down -v                       >>"$ACTIVE_LOG_FILE" 2>&1 || true
      fi
    else
      docker compose -f "$f" down                            >>"$ACTIVE_LOG_FILE" 2>&1 || true
    fi
    log_ok "[OK] composed down: $(basename "$f")"
  done
fi

# 3. catch any straggler aiteam-* containers (not in compose)
stragglers="$(docker ps --filter 'name=aiteam-' --format '{{.Names}}' || true)"
if [[ -n "$stragglers" ]]; then
  log_step "stopping straggler containers: $stragglers"
  echo "$stragglers" | xargs -r docker stop                   >>"$ACTIVE_LOG_FILE" 2>&1 || true
fi

# 4. record stop in state
state_set_next_action "System stopped manually via stop-system.sh. Run scripts/bootstrap.sh --resume to bring it back up."
state_add_known_issue \
  "manual-stop-$(now_compact)" \
  low \
  "Operator invoked stop-system.sh (remove_volumes=$REMOVE_VOLS)" \
  "Run scripts/bootstrap.sh --resume to restart and clear this issue." \
  "$ACTIVE_LOG_FILE" || true

# 5. final report
log_ok "stop-system.sh complete"
echo
docker ps --filter 'name=aiteam-' --format 'table {{.Names}}\t{{.Status}}' || true
echo
log_info "state: $(jq -c '{current_phase, current_phase_status}' "$STATE_FILE")"
