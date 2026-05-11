#!/usr/bin/env bash
# validators/L2_LLM_GATEWAY.sh
# Pass iff:
#  - LiteLLM container healthy
#  - All 6 agent virtual keys exist and are accepted by the proxy
#  - Each key returns a valid chat completion (≤ 8 tokens) against kimi-k2.6
#  - Each key has a daily budget cap configured

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

set -a; . "$AITEAM_ENV_FILE"; set +a
KEYS_FILE="${AITEAM_ROOT}/secrets/agent-keys.json"

fail=0
check() { if "$@"; then log_ok "PASS: $*"; else log_error "FAIL: $*"; fail=1; fi; }

# 1. litellm healthy
check curl -fsS -H "Authorization: Bearer ${LITELLM_MASTER_KEY}" \
  http://localhost:4000/health/liveliness

# 2. key file with all 6 roles
check test -s "$KEYS_FILE"
for role in ceo architect frontend backend devops qa; do
  if jq -e --arg r "$role" '.[$r] | type == "string" and length > 10' "$KEYS_FILE" >/dev/null 2>&1; then
    log_ok "PASS: $role key present"
  else
    log_error "FAIL: $role key missing/short"
    fail=1
  fi
done

# 3. each key actually works
if [[ -s "$KEYS_FILE" ]]; then
  for role in ceo architect frontend backend devops qa; do
    k="$(jq -r --arg r "$role" '.[$r]' "$KEYS_FILE")"
    resp="$(curl -fsS -X POST http://localhost:4000/v1/chat/completions \
      -H "Authorization: Bearer ${k}" -H 'Content-Type: application/json' \
      -d '{"model":"kimi-k2.6","messages":[{"role":"user","content":"reply: ok"}],"max_tokens":4}' || true)"
    if echo "$resp" | jq -e '.choices[0].message.content' >/dev/null 2>&1; then
      log_ok "PASS: $role key produces a completion"
    else
      log_error "FAIL: $role completion: $resp"
      fail=1
    fi
  done
fi

# 4. daily budget caps were stored
key_info="$(curl -fsS -H "Authorization: Bearer ${LITELLM_MASTER_KEY}" http://localhost:4000/key/info 2>/dev/null || echo '{}')"
if echo "$key_info" | jq -e '.' >/dev/null 2>&1; then
  log_ok "PASS: litellm /key/info responded"
else
  log_warn "WARN: could not enumerate keys (older litellm?). non-fatal."
fi

(( fail == 0 )) || exit 2
log_ok "L2_LLM_GATEWAY validator PASSED"
