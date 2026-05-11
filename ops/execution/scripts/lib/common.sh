# shellcheck shell=bash
# ops/execution/scripts/lib/common.sh
# Shared constants + small utilities. Source this from every script.
#   . "$(dirname "$0")/lib/common.sh"

set -euo pipefail

# --- paths ---------------------------------------------------------------
# EXEC_ROOT must be /…/ops/execution irrespective of where the script is invoked from.
EXEC_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
export EXEC_ROOT

export STATE_FILE="${EXEC_ROOT}/state/PHASE_STATE.json"
export STATE_SCHEMA="${EXEC_ROOT}/state/PHASE_STATE.schema.json"
export LOG_DIR="${EXEC_ROOT}/logs"
export CHECKPOINT_DIR="${EXEC_ROOT}/checkpoints"
export SUMMARY_DIR="${EXEC_ROOT}/summaries"
export PHASES_DIR="${EXEC_ROOT}/scripts/phases"
export VALIDATORS_DIR="${EXEC_ROOT}/scripts/validators"

# AI-team root on the host. Used for docker compose project, .env, etc.
export AITEAM_ROOT="${AITEAM_ROOT:-/opt/aiteam}"
export AITEAM_ENV_FILE="${AITEAM_ENV_FILE:-${AITEAM_ROOT}/.env}"
export COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-aiteam}"

# Phase order is THE source of truth for "next phase".
export PHASE_ORDER=(
  L0_FOUNDATION
  L1_INFRASTRUCTURE
  L2_LLM_GATEWAY
  L3_SINGLE_AGENT
  L4_MULTI_AGENT
  L5_GIT_INTEGRATION
  L6_AUTONOMOUS_EPIC
  L7_PRODUCTION_HARDENING
)

# --- term colours (only if stdout is a TTY) ------------------------------
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'
  C_DIM=$'\033[2m'
  C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'
  C_BOLD=$'\033[1m'
else
  C_RESET=''; C_DIM=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_BOLD=''
fi
export C_RESET C_DIM C_RED C_GREEN C_YELLOW C_BLUE C_BOLD

# --- tiny helpers --------------------------------------------------------
now_iso() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
now_compact() { date -u +"%Y-%m-%dT%H-%M-%SZ"; }

die() {
  printf '%sERROR%s %s\n' "$C_RED" "$C_RESET" "$*" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found on PATH: $1"
}

require_root_or_sudo() {
  if [[ "$(id -u)" -ne 0 ]]; then
    command -v sudo >/dev/null 2>&1 || die "Not root and sudo not installed"
    SUDO=sudo
  else
    SUDO=""
  fi
  export SUDO
}

# Returns the next phase after $1, or "DONE" if $1 is the last one.
next_phase_of() {
  local current="$1" found=""
  for p in "${PHASE_ORDER[@]}"; do
    if [[ -n "$found" ]]; then
      echo "$p"
      return 0
    fi
    [[ "$p" == "$current" ]] && found=1
  done
  echo "DONE"
}

# Returns 0 if $1 is a known phase id, 1 otherwise.
is_known_phase() {
  local p="$1"
  for x in "${PHASE_ORDER[@]}" DONE; do
    [[ "$p" == "$x" ]] && return 0
  done
  return 1
}

. "${EXEC_ROOT}/scripts/lib/log.sh"
. "${EXEC_ROOT}/scripts/lib/state.sh"
. "${EXEC_ROOT}/scripts/lib/checkpoint.sh"
