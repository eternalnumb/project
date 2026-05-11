#!/usr/bin/env bash
# ops/execution/scripts/rollback.sh
# Roll the system back to the last successful checkpoint.
#
# Modes:
#   --auto                    pick last_successful_checkpoint from state
#   --to-checkpoint <id>      "L1:postgres-up" form
#   --snapshot <tag>          restore a specific tagged snapshot
#   --dry-run                 print what it would do; do not execute

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/lib/common.sh"

ACTIVE_LOG_FILE="$(open_phase_log "rollback")"
export ACTIVE_LOG_FILE

MODE=""; TARGET=""; DRY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --auto) MODE=auto; shift ;;
    --to-checkpoint) MODE=cp; TARGET="$2"; shift 2 ;;
    --snapshot) MODE=snap; TARGET="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    *) die "Unknown arg: $1" ;;
  esac
done
[[ -z "$MODE" ]] && MODE=auto

if [[ "$MODE" == "auto" ]]; then
  TARGET="$(state_read .last_successful_checkpoint)"
  [[ "$TARGET" == "null" || -z "$TARGET" ]] && die "No last_successful_checkpoint recorded. Nothing to roll back to."
fi

log_warn "Rolling back. mode=$MODE target=$TARGET dry=$DRY"

dry_or_run() {
  if [[ "$DRY" == "1" ]]; then
    log_info "[dry] $*"
  else
    "$@"
  fi
}

# 1) Find a snapshot tag to restore.
SNAP_TAG=""
if [[ "$MODE" == "snap" ]]; then
  SNAP_TAG="$TARGET"
elif [[ "$MODE" == "cp" || "$MODE" == "auto" ]]; then
  phase="${TARGET%%:*}"
  pre_tag_glob="${CHECKPOINT_DIR}/pre-${phase}-*.pg.sql"
  # newest pre-phase pg dump
  SNAP_TAG="$(ls -t $pre_tag_glob 2>/dev/null | head -1 | sed -E 's#.*/(pre-[^.]+)\.pg\.sql#\1#' || true)"
fi

if [[ -z "$SNAP_TAG" ]]; then
  log_warn "No DB snapshot found; rollback will only reset state file + git tag (best effort)."
fi

# 2) Stop services that are listed as active (best-effort; ignore errors).
log_step "Stopping aiteam containers"
dry_or_run docker ps --format '{{.Names}}' | grep '^aiteam-' | xargs -r docker stop || true

# 3) Restore postgres dump if we have one.
if [[ -n "$SNAP_TAG" && -f "${CHECKPOINT_DIR}/${SNAP_TAG}.pg.sql" ]]; then
  log_step "Restoring postgres from ${SNAP_TAG}.pg.sql"
  dry_or_run docker start aiteam-postgres || true
  sleep 3
  dry_or_run bash -c "cat '${CHECKPOINT_DIR}/${SNAP_TAG}.pg.sql' | docker exec -i aiteam-postgres psql -U postgres"
fi

# 4) Restore Qdrant snapshot if recorded.
if [[ -n "$SNAP_TAG" && -f "${CHECKPOINT_DIR}/${SNAP_TAG}.qdrant.json" ]]; then
  log_step "Triggering Qdrant restore from ${SNAP_TAG}.qdrant.json (manual API call may be required for per-collection restore)"
  log_info "See: https://qdrant.tech/documentation/concepts/snapshots/"
fi

# 5) Git reset on the aiteam working tree if a tag exists.
if [[ -d "${AITEAM_ROOT}/.git" && -n "$SNAP_TAG" ]]; then
  if (cd "$AITEAM_ROOT" && git rev-parse "snap/${SNAP_TAG}" >/dev/null 2>&1); then
    log_step "git checkout snap/${SNAP_TAG} (read-only — operator must merge manually)"
    dry_or_run bash -c "cd '$AITEAM_ROOT' && git checkout 'snap/${SNAP_TAG}' --detach"
  fi
fi

# 6) Mark state.
state_write_atomic "
  .current_phase_status = \"rolled_back\"
  | .retry.attempts = 0
  | .known_issues += [{
      id: \"rollback-$(now_compact)\",
      severity: \"high\",
      summary: \"Rolled back to $TARGET (snap=$SNAP_TAG)\",
      workaround: \"Inspect logs/, fix root cause, then re-run phase-runner.sh\",
      linked_log: \"$ACTIVE_LOG_FILE\"
    }]
  | .updated_at = \"$(now_iso)\"
  | .updated_by = \"rollback.sh\"
"

log_ok "Rollback complete. Inspect $ACTIVE_LOG_FILE and the latest entry in summaries/ before re-running."
