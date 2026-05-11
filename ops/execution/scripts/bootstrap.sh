#!/usr/bin/env bash
# ops/execution/scripts/bootstrap.sh
# ─────────────────────────────────────────────────────────────────────────────
# Self-bootstrapping AI Operator — single entry point.
#
# What the operator does, in order, by default:
#   1) Verify minimum host requirements (RAM / disk / kernel / arch)
#   2) Install host dependencies      (scripts/bootstrap/install-dependencies.sh)
#   3) Install Docker Engine + compose (scripts/bootstrap/setup-docker.sh)
#   4) Create docker networks         (scripts/bootstrap/setup-networks.sh)
#   5) Init layout, .env, state file  (scripts/bootstrap/init-state.sh)
#   6) Start the autonomous loop      (scripts/bootstrap/start-ai-loop.sh)
#
# Modes:
#   ./bootstrap.sh                  # full pipeline (steps 1..6)
#   ./bootstrap.sh --resume         # skip install steps if already present; resume the loop
#   ./bootstrap.sh --safe-mode      # full pipeline, but loop runs with AITEAM_SAFE_MODE=true
#   ./bootstrap.sh --infra-only     # bring up data-plane (L0..L3) and stop
#   ./bootstrap.sh --validate       # health + state check only; no mutation
#   ./bootstrap.sh --stop           # stop containers, keep data
#   ./bootstrap.sh --stop --remove-volumes   # also drop volumes (confirms)
#   ./bootstrap.sh --emergency      # interactive operator console
#   ./bootstrap.sh --dry-run        # print plan, do nothing
#   ./bootstrap.sh -h | --help
#
# Idempotent. Restart-safe. Every sub-step uses set -Eeuo pipefail + trap.
# ─────────────────────────────────────────────────────────────────────────────

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

BOOTSTRAP_DIR="${SCRIPT_DIR}/bootstrap"

# Defaults
MODE="full"
DRY=0
EXTRA_FLAGS=()

usage() { sed -n '2,33p' "$0"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --resume)         MODE="resume";     shift ;;
    --safe-mode)      MODE="safe";       shift ;;
    --infra-only)     MODE="infra-only"; shift ;;
    --validate)       MODE="validate";   shift ;;
    --stop)           MODE="stop";       shift ;;
    --remove-volumes) EXTRA_FLAGS+=("--remove-volumes"); shift ;;
    --force)          EXTRA_FLAGS+=("--force");          shift ;;
    --kill-loop)      EXTRA_FLAGS+=("--kill-loop");      shift ;;
    --emergency)      MODE="emergency";  shift ;;
    --dry-run)        DRY=1;             shift ;;
    -h|--help)        usage; exit 0 ;;
    *) die "unknown arg: $1 (try --help)" ;;
  esac
done

ACTIVE_LOG_FILE="$(open_phase_log bootstrap-main)"
export ACTIVE_LOG_FILE

BANNER="
╔═══════════════════════════════════════════════════════════════════════════╗
║  AI Team — Self-Bootstrapping Operator                                    ║
║  Repo:   eternalnumb/project                                              ║
║  Mode:   ${MODE}$( [[ $DRY == 1 ]] && echo ' (DRY-RUN)' )
║  Log:    ${ACTIVE_LOG_FILE}
╚═══════════════════════════════════════════════════════════════════════════╝
"
printf '%s' "$BANNER"
echo "$BANNER" >> "$ACTIVE_LOG_FILE"

# ─── trap handler ────────────────────────────────────────────────────────────
on_err() {
  local rc=$?
  log_error "bootstrap.sh aborted at line $1 (rc=$rc, cmd: $BASH_COMMAND)"
  state_set_next_action "bootstrap.sh failed at line $1. See $ACTIVE_LOG_FILE. Re-run with --resume after fix." || true
  exit "$rc"
}
trap 'on_err $LINENO' ERR

# ─── helpers ─────────────────────────────────────────────────────────────────
step() {
  # step "label" -- /path/to/script.sh [args...]
  local label="$1"; shift
  [[ "${1:-}" == "--" ]] && shift
  printf '\n%s▶ %s%s\n' "$C_BOLD" "$label" "$C_RESET"
  if [[ "$DRY" == "1" ]]; then
    log_info "[dry] would run: $*"
    log_ok "[OK] (dry) $label"
    return 0
  fi
  if "$@"; then
    log_ok "[OK] $label"
  else
    rc=$?
    log_error "[FAIL] $label (rc=$rc)"
    return "$rc"
  fi
}

precheck_host() {
  log_info "host: $(uname -srm) | $(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME" || echo unknown)"

  # arch
  case "$(uname -m)" in
    x86_64|amd64|aarch64|arm64) log_ok "[OK] arch supported: $(uname -m)" ;;
    *) die "Unsupported arch: $(uname -m). Need x86_64 or arm64." ;;
  esac

  # RAM
  if [[ -r /proc/meminfo ]]; then
    local kb gb
    kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
    gb=$(( (kb + 1024*1024 - 1) / (1024*1024) ))
    if (( gb < 8 )); then
      log_warn "[WARN] only ${gb} GiB RAM — recommended ≥ 16 GiB for production. May OOM at L1."
    else
      log_ok "[OK] RAM: ${gb} GiB"
    fi
  fi

  # disk on the AITEAM_ROOT parent
  local parent avail_gb
  parent="$(dirname "$AITEAM_ROOT")"
  [[ -d "$parent" ]] || parent="/"
  avail_gb="$(df -BG --output=avail "$parent" 2>/dev/null | tail -1 | tr -dc '0-9' || echo 0)"
  avail_gb="${avail_gb:-0}"
  if (( avail_gb < 20 )); then
    log_warn "[WARN] only ${avail_gb} GiB free on $parent — recommended ≥ 50 GiB."
  else
    log_ok "[OK] free disk on $parent: ${avail_gb} GiB"
  fi

  # DNS
  if getent hosts api.moonshot.ai >/dev/null 2>&1; then
    log_ok "[OK] DNS resolves api.moonshot.ai"
  else
    log_warn "[WARN] cannot resolve api.moonshot.ai — Kimi calls will fail later"
  fi

  # cgroups v2 (recommended)
  if mount | grep -q 'cgroup2'; then
    log_ok "[OK] cgroup v2 active"
  else
    log_warn "[WARN] cgroup v2 not detected — older docker isolation."
  fi
}

print_final_table() {
  local cur status comp
  cur="$(state_read .current_phase)"
  status="$(state_read .current_phase_status)"
  comp="$(jq -c '.completed_phases' "$STATE_FILE")"
  cat <<EOF

$( [[ -t 1 ]] && printf '%s' "$C_BOLD" )READY$( [[ -t 1 ]] && printf '%s' "$C_RESET" )
  state file:       ${STATE_FILE}
  env file:         ${AITEAM_ENV_FILE}
  current phase:    ${cur} (${status})
  completed phases: ${comp}
  log:              ${ACTIVE_LOG_FILE}

Next steps:
  ./scripts/bootstrap.sh --validate       # health + state snapshot
  ./scripts/bootstrap.sh --emergency      # interactive operator console
  ./scripts/bootstrap.sh --resume         # resume the loop
  ./scripts/bootstrap.sh --stop           # stop everything (data preserved)

EOF
}

# ─── dispatch by mode ────────────────────────────────────────────────────────
case "$MODE" in

  full)
    require_root_or_sudo
    step "0. precheck host"                  -- precheck_host
    step "1. install host dependencies"      -- "${BOOTSTRAP_DIR}/install-dependencies.sh"
    step "2. install docker + compose"       -- "${BOOTSTRAP_DIR}/setup-docker.sh"
    step "3. create docker networks"         -- "${BOOTSTRAP_DIR}/setup-networks.sh"
    step "4. init state + env"               -- "${BOOTSTRAP_DIR}/init-state.sh"
    log_info ""
    log_info "Foundation ready. Starting autonomous loop."
    log_info "If $AITEAM_ENV_FILE still has __change_me__ placeholders,"
    log_info "L1 will fail loudly. Edit it and re-run with --resume."
    log_info ""
    step "5. start autonomous loop"          -- "${BOOTSTRAP_DIR}/start-ai-loop.sh"
    print_final_table
    ;;

  resume)
    require_root_or_sudo
    log_info "resume mode: skipping install steps unless something is missing"
    if ! command -v docker >/dev/null 2>&1; then
      step "1. install host dependencies"    -- "${BOOTSTRAP_DIR}/install-dependencies.sh"
      step "2. install docker + compose"     -- "${BOOTSTRAP_DIR}/setup-docker.sh"
    else
      log_ok "[OK] docker already installed — skipping install steps"
    fi
    step "3. create docker networks (idempotent)" -- "${BOOTSTRAP_DIR}/setup-networks.sh"
    step "4. init state + env"               -- "${BOOTSTRAP_DIR}/init-state.sh"
    step "5. resume autonomous loop"         -- "${BOOTSTRAP_DIR}/start-ai-loop.sh"
    print_final_table
    ;;

  safe)
    require_root_or_sudo
    step "0. precheck host"                  -- precheck_host
    step "1. install host dependencies"      -- "${BOOTSTRAP_DIR}/install-dependencies.sh"
    step "2. install docker + compose"       -- "${BOOTSTRAP_DIR}/setup-docker.sh"
    step "3. create docker networks"         -- "${BOOTSTRAP_DIR}/setup-networks.sh"
    step "4. init state + env"               -- "${BOOTSTRAP_DIR}/init-state.sh"
    log_warn "SAFE-MODE: agents will not commit, open PRs, or submit epics."
    step "5. start autonomous loop (safe)"   -- "${BOOTSTRAP_DIR}/start-ai-loop.sh" --safe
    print_final_table
    ;;

  infra-only)
    require_root_or_sudo
    step "0. precheck host"                  -- precheck_host
    step "1. install host dependencies"      -- "${BOOTSTRAP_DIR}/install-dependencies.sh"
    step "2. install docker + compose"       -- "${BOOTSTRAP_DIR}/setup-docker.sh"
    step "3. create docker networks"         -- "${BOOTSTRAP_DIR}/setup-networks.sh"
    step "4. init state + env"               -- "${BOOTSTRAP_DIR}/init-state.sh"
    step "5. bring up data plane (L0..L3)"   -- "${BOOTSTRAP_DIR}/start-infra.sh"
    print_final_table
    ;;

  validate)
    step "validate-system.sh"                -- "${BOOTSTRAP_DIR}/validate-system.sh"
    ;;

  stop)
    require_root_or_sudo
    if (( ${#EXTRA_FLAGS[@]} > 0 )); then
      step "stop-system.sh ${EXTRA_FLAGS[*]}" -- "${BOOTSTRAP_DIR}/stop-system.sh" "${EXTRA_FLAGS[@]}"
    else
      step "stop-system.sh"                   -- "${BOOTSTRAP_DIR}/stop-system.sh"
    fi
    ;;

  emergency)
    exec "${BOOTSTRAP_DIR}/emergency-shell.sh"
    ;;

  *)
    die "internal: unknown MODE=$MODE"
    ;;
esac
