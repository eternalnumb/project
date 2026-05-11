#!/usr/bin/env bash
# ops/execution/scripts/bootstrap/emergency-shell.sh
# Interactive operator console for the AI infrastructure. Use this when the
# autonomous loop is stuck, a container is unhealthy, or you need to inspect
# the system without driving any phase.
#
# Read-mostly. The only mutating actions are explicit menu choices.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

trap 'log_error "emergency-shell.sh failed at line $LINENO (cmd: $BASH_COMMAND)"' ERR

ACTIVE_LOG_FILE="${ACTIVE_LOG_FILE:-$(open_phase_log emergency-shell)}"
export ACTIVE_LOG_FILE

CONTAINERS=(
  aiteam-postgres
  aiteam-redis
  aiteam-qdrant
  aiteam-tei
  aiteam-litellm
  aiteam-openhands
  aiteam-orchestrator
  aiteam-prometheus
  aiteam-grafana
  aiteam-loki
  aiteam-langfuse
)

print_menu() {
  cat <<MENU

${C_BOLD}=== aiteam emergency shell ===${C_RESET}
  1) Show PHASE_STATE.json (full)
  2) Show latest 5 summaries
  3) Show latest logs (current phase)
  4) Run healthcheck.sh
  5) docker ps + docker network ls
  6) Tail container logs (choose container)
  7) Exec into a container
  8) Restart a container
  9) docker compose down/up for a service group
 10) View last 5 checkpoints (current phase)
 11) Show known_issues
 12) Manually clear known_issue by ID
 13) Manually set current_phase_status (dangerous)
 14) Run validate-system.sh
 15) Open .env in \$EDITOR
 16) Trigger rollback.sh --dry-run
 17) Trigger rollback.sh --auto (DESTRUCTIVE — confirms)
  q) Quit

MENU
}

pick_container() {
  local c
  PS3="container> "
  select c in "${CONTAINERS[@]}" "(custom)" "(cancel)"; do
    case "$c" in
      "(cancel)") echo ""; return ;;
      "(custom)") read -rp "container name: " c; echo "$c"; return ;;
      "") continue ;;
      *) echo "$c"; return ;;
    esac
  done
}

confirm() {
  local prompt="$1"
  read -rp "$prompt (type 'yes' to confirm): " ans
  [[ "$ans" == "yes" ]]
}

while :; do
  print_menu
  read -rp "choice> " ch
  case "$ch" in
    1) jq . "$STATE_FILE" | less -R ;;
    2)
      ls -1t "$SUMMARY_DIR"/*.md 2>/dev/null | head -5 \
        | while read -r f; do
            printf '\n%s===%s %s\n' "$C_BOLD" "$C_RESET" "$f"
            head -40 "$f"
          done
      read -rp "[press enter]" _ ;;
    3)
      cur="$(state_read .current_phase)"
      d="${LOG_DIR}/${cur}"
      latest="$(ls -1t "$d"/*.log 2>/dev/null | head -1 || true)"
      [[ -n "$latest" ]] && less -R "$latest" || echo "no logs for $cur"
      ;;
    4)  "${EXEC_ROOT}/scripts/healthcheck.sh" | jq . || true ; read -rp "[press enter]" _ ;;
    5)
      docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
      echo ""
      docker network ls --filter name=aiteam --format 'table {{.Name}}\t{{.Driver}}'
      read -rp "[press enter]" _ ;;
    6)
      c="$(pick_container)"
      [[ -z "$c" ]] && continue
      echo "Ctrl-C to stop tailing"
      docker logs --tail 200 -f "$c" || true ;;
    7)
      c="$(pick_container)"
      [[ -z "$c" ]] && continue
      docker exec -it "$c" /bin/sh || docker exec -it "$c" /bin/bash || true ;;
    8)
      c="$(pick_container)"
      [[ -z "$c" ]] && continue
      confirm "Restart $c?" && docker restart "$c" ;;
    9)
      echo "Compose files in $AITEAM_ROOT/ops/compose:"
      ls -1 "$AITEAM_ROOT/ops/compose"/*.yml 2>/dev/null || echo "(none)"
      read -rp "compose file path: " f
      [[ -f "$f" ]] || { echo "no such file"; continue; }
      read -rp "action (up|down|restart|ps): " a
      case "$a" in
        up)      docker compose -f "$f" up -d ;;
        down)    confirm "down $f?" && docker compose -f "$f" down ;;
        restart) docker compose -f "$f" restart ;;
        ps)      docker compose -f "$f" ps ;;
        *)       echo "unknown action" ;;
      esac ;;
   10)
      cur="$(state_read .current_phase)"
      d="${CHECKPOINT_DIR}/${cur}"
      ls -1t "$d"/*.json 2>/dev/null | head -5 \
        | while read -r f; do
            printf '\n%s===%s %s\n' "$C_BOLD" "$C_RESET" "$f"
            jq . "$f"
          done
      read -rp "[press enter]" _ ;;
   11)
      jq '.known_issues' "$STATE_FILE"
      read -rp "[press enter]" _ ;;
   12)
      jq -r '.known_issues[].id' "$STATE_FILE" || true
      read -rp "issue id to clear: " iid
      [[ -z "$iid" ]] && continue
      state_clear_known_issue "$iid"
      log_ok "cleared $iid" ;;
   13)
      echo "current: $(state_read .current_phase_status)"
      read -rp "new status (not_started|running|validated|failed|rolled_back|blocked_on_human): " s
      case "$s" in
        not_started|running|validated|failed|rolled_back|blocked_on_human)
          confirm "force current_phase_status=$s?" || continue
          state_write_atomic ".current_phase_status = \"$s\" | .updated_at = \"$(now_iso)\" | .updated_by = \"emergency-shell\""
          log_warn "forced status=$s" ;;
        *) echo "invalid" ;;
      esac ;;
   14) "${SCRIPT_DIR}/validate-system.sh" || true; read -rp "[press enter]" _ ;;
   15) "${EDITOR:-vi}" "$AITEAM_ENV_FILE" ;;
   16) "${EXEC_ROOT}/scripts/rollback.sh" --dry-run || true; read -rp "[press enter]" _ ;;
   17) confirm "RUN rollback.sh --auto (destructive)?" && "${EXEC_ROOT}/scripts/rollback.sh" --auto ;;
    q|Q|quit|exit) break ;;
    *) echo "unknown choice" ;;
  esac
done

log_ok "emergency-shell exited cleanly"
