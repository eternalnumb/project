#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/install-dependencies.sh
# Install host packages required by the AI operator on Debian 12 (also works on
# Ubuntu 22.04+ and RHEL/Fedora — uses dnf if apt is unavailable).
#
# Idempotent. Safe to re-run.
#
# Installs:
#   jq, curl, git, ca-certificates, gnupg, lsb-release, make,
#   python3, python3-pip, python3-venv, python3-jsonschema,
#   uidmap (rootless docker), openssl, cron, tar, wget, file
#
# Does NOT install Docker — see setup-docker.sh.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "install-dependencies.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

require_root_or_sudo

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-deps)}"
export ACTIVE_LOG_FILE

log_info "==== install-dependencies.sh ===="
log_info "log: $ACTIVE_LOG_FILE"

DEBIAN_PKGS=(
  jq curl git ca-certificates gnupg lsb-release make
  python3 python3-pip python3-venv
  uidmap openssl cron tar wget file
  apt-transport-https software-properties-common
)

RHEL_PKGS=(
  jq curl git ca-certificates gnupg2 redhat-lsb-core make
  python3 python3-pip
  shadow-utils openssl cronie tar wget file
)

install_debian() {
  log_step "apt-get update"
  $SUDO DEBIAN_FRONTEND=noninteractive apt-get update -y          >>"$ACTIVE_LOG_FILE" 2>&1

  # Identify missing packages so we don't reinstall every time
  local missing=()
  for p in "${DEBIAN_PKGS[@]}"; do
    if ! dpkg -s "$p" >/dev/null 2>&1; then missing+=("$p"); fi
  done

  if (( ${#missing[@]} > 0 )); then
    log_step "apt-get install: ${missing[*]}"
    $SUDO DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      "${missing[@]}"                                              >>"$ACTIVE_LOG_FILE" 2>&1
  else
    log_info "all apt packages already installed"
  fi

  # python3-jsonschema may not exist as an apt package on every Debian — try apt first,
  # fall back to pip into the system python (per Debian 12 PEP 668: use --break-system-packages).
  if ! python3 -c 'import jsonschema' >/dev/null 2>&1; then
    if $SUDO apt-get install -y python3-jsonschema >>"$ACTIVE_LOG_FILE" 2>&1; then
      log_ok "python3-jsonschema installed via apt"
    else
      log_warn "apt package python3-jsonschema unavailable; falling back to pip"
      $SUDO pip3 install --quiet --break-system-packages jsonschema >>"$ACTIVE_LOG_FILE" 2>&1 || \
        $SUDO pip3 install --quiet jsonschema                       >>"$ACTIVE_LOG_FILE" 2>&1
      log_ok "python3-jsonschema installed via pip"
    fi
  else
    log_info "python3-jsonschema already importable"
  fi
}

install_rhel() {
  log_step "dnf install: ${RHEL_PKGS[*]}"
  $SUDO dnf install -y "${RHEL_PKGS[@]}"                          >>"$ACTIVE_LOG_FILE" 2>&1
  if ! python3 -c 'import jsonschema' >/dev/null 2>&1; then
    $SUDO pip3 install --quiet jsonschema                          >>"$ACTIVE_LOG_FILE" 2>&1
  fi
}

if [[ -f /etc/debian_version ]] || command -v apt-get >/dev/null 2>&1; then
  install_debian
elif command -v dnf >/dev/null 2>&1; then
  install_rhel
else
  die "Unsupported distro. Install required packages manually: ${DEBIAN_PKGS[*]}"
fi

# Verify everything we care about is actually on PATH / importable.
for cmd in jq curl git make python3 openssl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log_error "[FAIL] required command missing after install: $cmd"
    exit 2
  fi
  log_ok "[OK] $cmd present: $(command -v "$cmd")"
done

python3 -c 'import jsonschema; print("jsonschema", jsonschema.__version__)' \
  | tee -a "$ACTIVE_LOG_FILE" || { log_error "[FAIL] python jsonschema not importable"; exit 2; }
log_ok "[OK] python3 jsonschema importable"

log_ok "install-dependencies.sh complete"
