#!/usr/bin/env bash
# validators/L4_MULTI_AGENT.sh
# Pass iff:
#  - Orchestrator container healthy
#  - /agents/registry lists all 6 roles with status=idle
#  - A dryrun epic routes through CEO and Architect at minimum

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

fail=0

state="$(docker inspect --format '{{.State.Health.Status}}' aiteam-orchestrator 2>/dev/null || echo unknown)"
if [[ "$state" == "healthy" ]]; then log_ok "PASS: orchestrator healthy"; else log_error "FAIL: orchestrator state=$state"; fail=1; fi

if curl -fsS http://localhost:8000/healthz >/dev/null 2>&1; then
  log_ok "PASS: orchestrator /healthz"
else
  log_error "FAIL: orchestrator /healthz unreachable"
  fail=1
fi

registry="$(curl -fsS http://localhost:8000/agents/registry || echo '{}')"
for role in ceo architect frontend backend devops qa; do
  if echo "$registry" | jq -e --arg r "$role" '.agents[] | select(.id == $r and .status == "idle")' >/dev/null 2>&1; then
    log_ok "PASS: agent $role registered idle"
  else
    log_error "FAIL: agent $role not idle"
    fail=1
  fi
done

resp="$(curl -fsS -X POST http://localhost:8000/epics/dryrun \
  -H 'Content-Type: application/json' \
  -d '{"title":"validator dryrun","description":"echo round-trip"}' || echo '{}')"
if echo "$resp" | jq -e '.path | contains(["ceo","architect"])' >/dev/null 2>&1; then
  log_ok "PASS: dryrun routes through ceo+architect"
else
  log_error "FAIL: dryrun routing: $resp"
  fail=1
fi

(( fail == 0 )) || exit 2
log_ok "L4_MULTI_AGENT validator PASSED"
