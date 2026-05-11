# shellcheck shell=bash
# ops/execution/scripts/lib/log.sh
# Structured logging. Every line is mirrored to logs/<phase>/<ts>.log
# and (optionally) to stdout.

: "${EXEC_ROOT:?common.sh must be sourced first}"

# Set by phase-runner.sh before invoking a phase.
: "${ACTIVE_LOG_FILE:=${EXEC_ROOT}/logs/runner.log}"
export ACTIVE_LOG_FILE

_log_line() {
  # $1 level, $2..$N message
  local lvl="$1"; shift
  local ts msg colour
  ts="$(now_iso)"
  msg="$*"

  case "$lvl" in
    INFO)  colour="$C_BLUE" ;;
    WARN)  colour="$C_YELLOW" ;;
    ERROR) colour="$C_RED" ;;
    OK)    colour="$C_GREEN" ;;
    *)     colour="$C_DIM" ;;
  esac

  mkdir -p "$(dirname "$ACTIVE_LOG_FILE")"
  printf '%s [%s] %s\n' "$ts" "$lvl" "$msg" >> "$ACTIVE_LOG_FILE"
  printf '%s%s [%s]%s %s\n' "$colour" "$ts" "$lvl" "$C_RESET" "$msg"
}

log_info()  { _log_line INFO  "$*"; }
log_warn()  { _log_line WARN  "$*"; }
log_error() { _log_line ERROR "$*"; }
log_ok()    { _log_line OK    "$*"; }
log_step()  { _log_line STEP  "$*"; }

# Open a per-phase log file. Returns the path on stdout.
open_phase_log() {
  local phase="$1"
  local dir="${LOG_DIR}/${phase}"
  mkdir -p "$dir"
  local f="${dir}/$(now_compact).log"
  : > "$f"
  ACTIVE_LOG_FILE="$f"
  export ACTIVE_LOG_FILE
  echo "$f"
}

# Stream the output of a command into the active log AND to the terminal.
# Usage: run_logged "label" -- cmd arg arg
run_logged() {
  local label="$1"; shift
  if [[ "${1:-}" == "--" ]]; then shift; fi
  log_step "$label :: $*"
  # tee preserves exit code of the left side via PIPESTATUS
  { "$@" 2>&1; echo "__EXIT__=$?"; } | tee -a "$ACTIVE_LOG_FILE" | sed "s/^/    /"
  local rc
  rc="$(tail -n 50 "$ACTIVE_LOG_FILE" | grep -oE '__EXIT__=[0-9]+' | tail -n1 | cut -d= -f2)"
  if [[ "$rc" != "0" ]]; then
    log_error "$label FAILED (rc=$rc)"
    return "$rc"
  fi
  log_ok "$label OK"
}
