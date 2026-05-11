#!/usr/bin/env bash
# phases/L3_SINGLE_AGENT.sh
# Stand up OpenHands and verify a single agent (architect) can answer
# end-to-end through LiteLLM → Kimi K2.6 inside a sandbox.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L3_SINGLE_AGENT ==="

set -a; . "$AITEAM_ENV_FILE"; set +a
KEYS_FILE="${AITEAM_ROOT}/secrets/agent-keys.json"
[[ -s "$KEYS_FILE" ]] || die "agent-keys.json missing; rerun L2_LLM_GATEWAY"
ARCH_KEY="$(jq -r '.architect' "$KEYS_FILE")"
[[ "$ARCH_KEY" != "null" && -n "$ARCH_KEY" ]] || die "architect key missing"

COMPOSE_DIR="${AITEAM_ROOT}/ops/compose"
mkdir -p "$COMPOSE_DIR" "${AITEAM_ROOT}/openhands-state" "${AITEAM_ROOT}/workspace"
OH_COMPOSE="${COMPOSE_DIR}/openhands.yml"

if [[ ! -f "$OH_COMPOSE" ]]; then
  cat > "$OH_COMPOSE" <<'YML'
name: aiteam-openhands
networks:
  aiteam_internal:
    external: true
  aiteam_edge:
    external: true
services:
  openhands:
    image: docker.all-hands.dev/all-hands-ai/openhands:0.36
    container_name: aiteam-openhands
    pull_policy: missing
    environment:
      SANDBOX_RUNTIME_CONTAINER_IMAGE: docker.all-hands.dev/all-hands-ai/runtime:0.36-nikolaik
      LLM_API_KEY: ${OPENHANDS_LLM_KEY}
      LLM_BASE_URL: http://aiteam-litellm:4000
      LLM_MODEL: openai/kimi-k2.6
      WORKSPACE_BASE: /opt/workspace
      LOG_ALL_EVENTS: "true"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - ${AITEAM_ROOT}/openhands-state:/.openhands-state
      - ${AITEAM_ROOT}/workspace:/opt/workspace
    ports: ["3001:3000"]
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- http://localhost:3000/api/health | grep -q ok || exit 1"]
      interval: 15s
      timeout: 5s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal, aiteam_edge]
YML
fi
checkpoint_record L3_SINGLE_AGENT openhands-compose-ready passed "$OH_COMPOSE"

log_step "docker compose up -d openhands (this pulls ~3GB on first run)"
( cd "$COMPOSE_DIR" && \
  env "OPENHANDS_LLM_KEY=${ARCH_KEY}" "AITEAM_ROOT=${AITEAM_ROOT}" \
    docker compose -f "$OH_COMPOSE" up -d )

deadline=$(( $(date +%s) + 600 ))
while :; do
  state="$(docker inspect --format '{{.State.Health.Status}}' aiteam-openhands 2>/dev/null || echo unknown)"
  [[ "$state" == "healthy" ]] && break
  (( $(date +%s) > deadline )) && die "openhands never became healthy (image pull stalled?)"
  sleep 6
done
state_add_service openhands
checkpoint_record L3_SINGLE_AGENT openhands-up passed "container healthy on :3001"

# Smoke test: a one-turn task. We do it via the LiteLLM proxy directly using
# the architect key (sandboxed conversation through OpenHands is exercised in L4).
resp="$(curl -fsS -X POST http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer ${ARCH_KEY}" \
  -H 'Content-Type: application/json' \
  -d '{"model":"kimi-k2.6","messages":[
        {"role":"system","content":"You are a Senior System Architect. Answer in one line."},
        {"role":"user","content":"List 3 invariants for a multi-tenant SaaS DB."}],
       "max_tokens":120}' )"
if echo "$resp" | jq -e '.choices[0].message.content' >/dev/null 2>&1; then
  content="$(jq -r '.choices[0].message.content' <<<"$resp" | head -c 200)"
  log_ok "architect end-to-end ping OK: $content"
  checkpoint_record L3_SINGLE_AGENT architect-ping-success passed "$content"
else
  log_error "architect ping failed: $resp"
  checkpoint_record L3_SINGLE_AGENT architect-ping-success failed "$resp"
  exit 3
fi

log_ok "L3_SINGLE_AGENT phase script complete"
