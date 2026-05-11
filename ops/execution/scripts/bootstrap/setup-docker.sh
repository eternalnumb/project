#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/setup-docker.sh
# Install Docker Engine + Compose plugin (Debian/Ubuntu/RHEL).
# Enables the daemon, adds the invoking user to the docker group, verifies
# the install with `docker info` and `docker compose version`.
#
# Idempotent. Safe to re-run.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "setup-docker.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

require_root_or_sudo

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log bootstrap-docker)}"
export ACTIVE_LOG_FILE

log_info "==== setup-docker.sh ===="
log_info "log: $ACTIVE_LOG_FILE"

install_docker_via_get_docker_com() {
  log_step "Installing Docker Engine via https://get.docker.com"
  if ! curl -fsSL https://get.docker.com -o /tmp/get-docker.sh; then
    die "Could not download get-docker.sh — check DNS / proxy"
  fi
  $SUDO sh /tmp/get-docker.sh                                >>"$ACTIVE_LOG_FILE" 2>&1
  rm -f /tmp/get-docker.sh
}

# 1. install if missing
if ! command -v docker >/dev/null 2>&1; then
  install_docker_via_get_docker_com
else
  log_info "docker already installed: $(docker --version)"
fi

# 2. daemon up
if ! $SUDO systemctl is-active --quiet docker; then
  log_step "enabling and starting docker daemon"
  $SUDO systemctl enable --now docker                       >>"$ACTIVE_LOG_FILE" 2>&1
fi
$SUDO systemctl is-active --quiet docker \
  || die "docker daemon failed to start — see 'journalctl -u docker'"
log_ok "[OK] docker daemon active"

# 3. compose plugin
if ! docker compose version >/dev/null 2>&1; then
  log_step "installing docker-compose-plugin"
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get install -y docker-compose-plugin          >>"$ACTIVE_LOG_FILE" 2>&1
  elif command -v dnf >/dev/null 2>&1; then
    $SUDO dnf install -y docker-compose-plugin              >>"$ACTIVE_LOG_FILE" 2>&1
  else
    die "Cannot install docker compose plugin: unknown package manager"
  fi
fi
log_ok "[OK] $(docker compose version | head -1)"

# 4. add invoking user to docker group if not root
INVOKING_USER="${SUDO_USER:-$USER}"
if [[ -n "$INVOKING_USER" && "$INVOKING_USER" != "root" ]]; then
  if ! id -nG "$INVOKING_USER" | tr ' ' '\n' | grep -qx docker; then
    log_step "adding $INVOKING_USER to docker group"
    $SUDO usermod -aG docker "$INVOKING_USER"               >>"$ACTIVE_LOG_FILE" 2>&1
    log_warn "[OK] $INVOKING_USER added to docker group. New shell required for non-sudo docker calls."
  else
    log_info "$INVOKING_USER already in docker group"
  fi
fi

# 5. smoke test — use sudo for verification since the user may not yet have a fresh shell
if $SUDO docker info >/dev/null 2>&1; then
  log_ok "[OK] docker info responsive"
else
  die "docker info failed — daemon may be unhealthy"
fi

# 6. tune daemon for production (small, only if running as root and config missing)
DAEMON_JSON=/etc/docker/daemon.json
if [[ ! -f "$DAEMON_JSON" ]]; then
  log_step "writing $DAEMON_JSON (log rotation, live-restore, default-address-pools)"
  $SUDO mkdir -p /etc/docker
  $SUDO tee "$DAEMON_JSON" >/dev/null <<'JSON'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "20m",
    "max-file": "5"
  },
  "live-restore": true,
  "default-address-pools": [
    { "base": "172.30.0.0/16", "size": 24 }
  ]
}
JSON
  log_step "restarting docker to pick up daemon.json"
  $SUDO systemctl restart docker                            >>"$ACTIVE_LOG_FILE" 2>&1
  sleep 2
  $SUDO systemctl is-active --quiet docker \
    || die "docker did not come back up after daemon.json change"
  log_ok "[OK] daemon.json applied"
else
  log_info "$DAEMON_JSON already exists, leaving alone"
fi

log_ok "setup-docker.sh complete"
