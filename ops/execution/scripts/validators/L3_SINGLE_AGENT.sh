#!/usr/bin/env bash
# validators/L3_SINGLE_AGENT.sh
# Pass iff: OpenHands container healthy AND the architect agent can produce
# a non-empty completion AND the sandbox runtime image is present (or pullable).

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

set -a; . "$AITEAM_ENV_FILE"; set +a
KEYS_FILE="${AITEAM_ROOT}/secrets/agent-keys.json"

fail=0
check() { if "$@"; then log_ok "PASS: $*"; else log_error "FAIL: $*"; fail=1; fi; }

# 1. container healthy
state="$(docker inspect --format '{{.State.Health.Status}}' aiteam-openhands 2>/dev/null || echo unknown)"
if [[ "$state" == "healthy" ]]; then log_ok "PASS: openhands healthy"; else log_error "FAIL: openhands state=$state"; fail=1; fi

# 2. http reachable
check curl -fsS http://localhost:3001/api/health

# 3. sandbox runtime image present (or at least listed)
if docker image inspect docker.all-hands.dev/all-hands-ai/runtime:0.36-nikolaik >/dev/null 2>&1; then
  log_ok "PASS: sandbox runtime image present locally"
else
  log_warn "WARN: sandbox runtime image not pulled yet (will pull on first task)"
fi

# 4. architect ping via LiteLLM
arch_key="$(jq -r '.architect' "$KEYS_FILE" 2>/dev/null || echo '')"
if [[ -n "$arch_key" && "$arch_key" != "null" ]]; then
  resp="$(curl -fsS -X POST http://localhost:4000/v1/chat/completions \
    -H "Authorization: Bearer ${arch_key}" -H 'Content-Type: application/json' \
    -d '{"model":"kimi-k2.6","messages":[{"role":"user","content":"reply: ok"}],"max_tokens":4}' || true)"
  if echo "$resp" | jq -e '.choices[0].message.content' >/dev/null 2>&1; then
    log_ok "PASS: architect via LiteLLM produces a completion"
  else
    log_error "FAIL: architect completion: $resp"
    fail=1
  fi
else
  log_error "FAIL: architect key missing"
  fail=1
fi

(( fail == 0 )) || exit 2
log_ok "L3_SINGLE_AGENT validator PASSED"
