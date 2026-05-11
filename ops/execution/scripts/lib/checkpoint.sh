# shellcheck shell=bash
# ops/execution/scripts/lib/checkpoint.sh
# Append-only checkpoints. Each checkpoint == one validated atomic step.

: "${CHECKPOINT_DIR:?common.sh must be sourced first}"

# checkpoint_record <phase> <name> <status> [evidence_text]
checkpoint_record() {
  local phase="$1" name="$2" status="$3" evidence="${4:-}"
  local dir="${CHECKPOINT_DIR}/${phase}"
  mkdir -p "$dir"
  local file="${dir}/${name}.json"
  jq -n \
    --arg phase    "$phase" \
    --arg name     "$name" \
    --arg status   "$status" \
    --arg at       "$(now_iso)" \
    --arg evidence "$evidence" \
    '{phase:$phase, name:$name, status:$status, at:$at, evidence:$evidence}' \
    > "$file"

  state_write_atomic "
    .checkpoints += [{
      phase: \"$phase\",
      name: \"$name\",
      status: \"$status\",
      at: \"$(now_iso)\",
      evidence: $(jq -n --arg v "$evidence" '$v')
    }]
    | .last_successful_checkpoint = (if \"$status\" == \"passed\" then \"$phase:$name\" else .last_successful_checkpoint end)
    | .updated_at = \"$(now_iso)\"
    | .updated_by = \"phase-runner\"
  "
}

checkpoint_snapshot() {
  # Take a tagged DB+Qdrant snapshot if those services are up.
  # No-op for L0 (no services yet). Real implementation lives in /ops/scripts/snapshot.sh
  local tag="${1:-pre-$(state_read .current_phase)-$(now_compact)}"
  log_step "checkpoint_snapshot tag=$tag"

  if docker ps --format '{{.Names}}' 2>/dev/null | grep -q '^aiteam-postgres$'; then
    docker exec aiteam-postgres pg_dumpall -U postgres \
      > "${CHECKPOINT_DIR}/${tag}.pg.sql" 2>>"$ACTIVE_LOG_FILE" \
      && log_ok "postgres dumped -> ${tag}.pg.sql"
  fi

  if docker ps --format '{{.Names}}' 2>/dev/null | grep -q '^aiteam-qdrant$'; then
    curl -fsS -X POST "http://localhost:6333/snapshots" \
      >> "${CHECKPOINT_DIR}/${tag}.qdrant.json" 2>>"$ACTIVE_LOG_FILE" \
      && log_ok "qdrant snapshot requested -> ${tag}.qdrant.json"
  fi

  if [[ -d "${AITEAM_ROOT}/.git" ]]; then
    (cd "$AITEAM_ROOT" && git tag -f "snap/$tag" >/dev/null 2>&1) \
      && log_ok "git tag snap/$tag"
  fi

  state_set_rollback_available true
  echo "$tag"
}
