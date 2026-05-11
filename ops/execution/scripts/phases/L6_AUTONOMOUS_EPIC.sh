#!/usr/bin/env bash
# phases/L6_AUTONOMOUS_EPIC.sh
# Drive the first real epic through the full team end-to-end.
# THIS PHASE BLOCKS ON THE HUMAN at the merge-to-main gate.
#
# Behavior:
#   - File epic "hello-saas" via orchestrator API
#   - Poll for the PR opened by the team
#   - Mark current_phase_status=blocked_on_human until a human merges
#   - Once merged, advance.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L6_AUTONOMOUS_EPIC ==="

set -a; . "$AITEAM_ENV_FILE"; set +a

# Safe-mode short-circuit: do not submit any autonomous epic against the
# live repo. Record that L6 ran but submission was suppressed; block on
# human to either flip safe mode off or accept this phase as a no-op.
if [[ "${AITEAM_SAFE_MODE:-false}" == "true" ]]; then
  log_warn "AITEAM_SAFE_MODE=true — L6 will NOT submit the seed epic."
  checkpoint_record L6_AUTONOMOUS_EPIC epic-submitted skipped "safe-mode: submission suppressed"
  state_write_atomic "
    .current_phase_status = \"blocked_on_human\"
    | .operator.human_required = true
    | .operator.human_action_summary = \"Safe mode prevented epic submission. Set AITEAM_SAFE_MODE=false in $AITEAM_ENV_FILE and re-run scripts/phase-runner.sh to actually drive the team. Or accept this as a dry-run and skip L6.\"
    | .updated_at = \"$(now_iso)\"
    | .updated_by = \"L6_AUTONOMOUS_EPIC\"
  "
  log_warn "BLOCKED ON HUMAN: flip AITEAM_SAFE_MODE=false in .env and re-run."
  exit 0
fi

EPIC_FILE="${EXEC_ROOT}/roadmap/seed-epic.json"
if [[ ! -f "$EPIC_FILE" ]]; then
  cat > "$EPIC_FILE" <<'JSON'
{
  "title": "hello-saas",
  "description": "Create the minimum viable scaffold of a SaaS: Next.js 15 marketing landing page that calls a /api/health endpoint served by Fastify. CI must pass. No DB yet. Single PR.",
  "acceptance_criteria": [
    "apps/web/ scaffolded with Next.js 15 + Tailwind + shadcn",
    "apps/api/ scaffolded with Fastify + TypeScript",
    "GET /api/health returns {\"status\":\"ok\"} with 200",
    "Landing page fetches /api/health and renders the JSON",
    "GitHub Actions: lint + typecheck + test green",
    "All work merged via one PR; CODEOWNERS reviews applied"
  ],
  "non_goals": ["database", "auth", "billing"],
  "owner_agent": "ceo",
  "max_usd": 12,
  "max_minutes": 90
}
JSON
fi

# 1. submit (idempotent — orchestrator dedupes by title)
submit="$(curl -fsS -X POST http://localhost:8000/epics \
  -H 'Content-Type: application/json' \
  -d @"$EPIC_FILE" || true)"
epic_id="$(jq -r '.id // empty' <<<"$submit")"
if [[ -z "$epic_id" ]]; then
  log_error "could not submit epic: $submit"
  checkpoint_record L6_AUTONOMOUS_EPIC epic-submitted failed "$submit"
  exit 3
fi
log_ok "epic submitted: $epic_id"
checkpoint_record L6_AUTONOMOUS_EPIC epic-submitted passed "id=$epic_id"

# 2. block until orchestrator reports a PR url (max wall = epic.max_minutes + 30 buffer)
max_minutes="$(jq -r '.max_minutes' "$EPIC_FILE")"
deadline=$(( $(date +%s) + 60 * (max_minutes + 30) ))
pr_url=""
while :; do
  status="$(curl -fsS "http://localhost:8000/epics/${epic_id}" || true)"
  pr_url="$(jq -r '.pr_url // empty' <<<"$status")"
  state="$(jq -r '.state // empty' <<<"$status")"
  log_info "epic ${epic_id} state=${state} pr=${pr_url:-<none>}"
  if [[ -n "$pr_url" && "$state" == "pr_opened" ]]; then break; fi
  if [[ "$state" == "failed" ]]; then
    log_error "epic failed in-flight: $status"
    checkpoint_record L6_AUTONOMOUS_EPIC epic-pr-opened failed "$status"
    exit 4
  fi
  if (( $(date +%s) > deadline )); then
    log_error "epic ${epic_id} exceeded wall budget without a PR"
    checkpoint_record L6_AUTONOMOUS_EPIC epic-pr-opened failed "wall-budget"
    exit 5
  fi
  sleep 30
done
log_ok "epic PR opened: $pr_url"
checkpoint_record L6_AUTONOMOUS_EPIC epic-pr-opened passed "$pr_url"

# 3. now block on a human review/merge. We record the blocked state and exit 0
#    so the runner stops the loop. validate-phase will pass only after merge.
state_write_atomic "
  .current_phase_status = \"blocked_on_human\"
  | .operator.human_required = true
  | .operator.human_action_summary = \"Review and merge PR: ${pr_url}. After merge, re-run scripts/phase-runner.sh to advance.\"
  | .updated_at = \"$(now_iso)\"
  | .updated_by = \"L6_AUTONOMOUS_EPIC\"
"
log_warn "BLOCKED ON HUMAN: review and merge ${pr_url}, then run ./scripts/phase-runner.sh again."

# Phase script exits 0; validator decides whether we are truly complete.
exit 0
