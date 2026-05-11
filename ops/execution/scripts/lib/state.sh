# shellcheck shell=bash
# ops/execution/scripts/lib/state.sh
# Read/write PHASE_STATE.json. All writes are atomic (tmp + mv).

: "${STATE_FILE:?common.sh must be sourced first}"

require_cmd jq

state_read() {
  # state_read .current_phase
  jq -r "$1" "$STATE_FILE"
}

state_write_atomic() {
  # state_write_atomic <jq filter that produces the new JSON>
  local filter="$1"
  local tmp
  tmp="$(mktemp "${STATE_FILE}.XXXXXX")"
  jq "$filter" "$STATE_FILE" > "$tmp"
  python3 - "$tmp" "$STATE_SCHEMA" <<'PY' || { rm -f "$tmp"; die "PHASE_STATE.json fails schema validation"; }
import json, sys
try:
    import jsonschema
except ImportError:
    sys.exit(0)  # schema check is best-effort; skip if jsonschema not installed
new_path, schema_path = sys.argv[1], sys.argv[2]
with open(new_path) as f: data = json.load(f)
with open(schema_path) as f: schema = json.load(f)
jsonschema.validate(data, schema)
PY
  mv "$tmp" "$STATE_FILE"
}

state_set_current_phase() {
  local phase="$1" status="${2:-running}"
  is_known_phase "$phase" || die "Unknown phase id: $phase"
  state_write_atomic "
    .current_phase = \"$phase\"
    | .current_phase_status = \"$status\"
    | .updated_at = \"$(now_iso)\"
    | .updated_by = \"phase-runner\"
  "
}

state_mark_phase_completed() {
  local phase="$1"
  state_write_atomic "
    .completed_phases = (.completed_phases + [\"$phase\"] | unique)
    | .current_phase_status = \"validated\"
    | .retry.attempts = 0
    | .updated_at = \"$(now_iso)\"
    | .updated_by = \"phase-runner\"
  "
}

state_record_failure() {
  local phase="$1" reason="$2"
  state_write_atomic "
    .failed_phases += [{
      phase: \"$phase\",
      at: \"$(now_iso)\",
      reason: \"$(printf '%s' "$reason" | jq -Rs . | sed 's/^"//; s/"$//')\",
      attempts: (.retry.attempts // 0) + 1
    }]
    | .current_phase_status = \"failed\"
    | .retry.attempts = (.retry.attempts // 0) + 1
    | .updated_at = \"$(now_iso)\"
    | .updated_by = \"phase-runner\"
  "
}

state_add_service() {
  local svc="$1"
  state_write_atomic ".active_services = (.active_services + [\"$svc\"] | unique) | .updated_at = \"$(now_iso)\""
}

state_remove_service() {
  local svc="$1"
  state_write_atomic ".active_services = (.active_services - [\"$svc\"]) | .updated_at = \"$(now_iso)\""
}

state_set_next_action() {
  local na="$1"
  state_write_atomic ".next_action = \"$(printf '%s' "$na" | jq -Rs . | sed 's/^"//; s/"$//')\" | .updated_at = \"$(now_iso)\""
}

state_set_rollback_available() {
  local v="$1"
  case "$v" in true|false) ;; *) die "rollback_available must be true|false";; esac
  state_write_atomic ".rollback_available = $v | .updated_at = \"$(now_iso)\""
}

state_add_known_issue() {
  local id="$1" sev="$2" summary="$3" workaround="${4:-}" linked_log="${5:-}"
  state_write_atomic "
    .known_issues += [{
      id: \"$id\", severity: \"$sev\",
      summary: $(jq -n --arg v "$summary" '$v'),
      workaround: $(jq -n --arg v "$workaround" '$v'),
      linked_log: $(jq -n --arg v "$linked_log" '$v')
    }]
    | .updated_at = \"$(now_iso)\"
  "
}

state_clear_known_issue() {
  local id="$1"
  state_write_atomic ".known_issues |= map(select(.id != \"$id\")) | .updated_at = \"$(now_iso)\""
}

state_increment_budget() {
  local minutes="$1" usd="$2"
  state_write_atomic "
    .budgets.wall_clock_minutes_spent += $minutes
    | .budgets.usd_spent += $usd
    | .updated_at = \"$(now_iso)\"
  "
}

state_budget_exceeded() {
  local mins usd cap_m cap_u
  mins="$(state_read '.budgets.wall_clock_minutes_spent')"
  usd="$(state_read '.budgets.usd_spent')"
  cap_m="$(state_read '.budgets.wall_clock_minutes_cap')"
  cap_u="$(state_read '.budgets.usd_cap')"
  awk -v a="$mins" -v b="$cap_m" 'BEGIN{exit !(a>=b)}' && return 0 || true
  awk -v a="$usd"  -v b="$cap_u" 'BEGIN{exit !(a>=b)}' && return 0 || true
  return 1
}
