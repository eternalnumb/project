#!/usr/bin/env bash
# phases/L4_MULTI_AGENT.sh
# Bring up the LangGraph orchestrator + register all 6 agents in idle state.
# Writes /opt/aiteam/ops/orchestrator/agents.yaml on the fly if missing and
# brings up the orchestrator container, which is expected to expose /healthz
# and /agents/registry endpoints.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L4_MULTI_AGENT ==="

set -a; . "$AITEAM_ENV_FILE"; set +a
KEYS_FILE="${AITEAM_ROOT}/secrets/agent-keys.json"
[[ -s "$KEYS_FILE" ]] || die "agent-keys.json missing; rerun L2_LLM_GATEWAY"

COMPOSE_DIR="${AITEAM_ROOT}/ops/compose"
ORCH_DIR="${AITEAM_ROOT}/ops/orchestrator"
mkdir -p "$COMPOSE_DIR" "$ORCH_DIR"
ORCH_COMPOSE="${COMPOSE_DIR}/orchestrator.yml"
AGENTS_CFG="${ORCH_DIR}/agents.yaml"

# 1. agent registry config
if [[ ! -f "$AGENTS_CFG" ]]; then
  cat > "$AGENTS_CFG" <<'YML'
agents:
  - id: ceo
    role: CEO
    system_prompt_file: prompts/ceo.md
    model: kimi-k2.6
    max_context_tokens: 200000
    max_output_tokens: 4000
    daily_usd_cap: 2
    owns:
      paths: ["docs/product/**", "docs/roadmap.md"]
    capabilities: [filesystem:read, github:issues:write]

  - id: architect
    role: System Architect
    system_prompt_file: prompts/architect.md
    model: kimi-k2.6
    max_context_tokens: 200000
    max_output_tokens: 6000
    daily_usd_cap: 8
    owns:
      paths: ["docs/architecture/**", "docs/adr/**", "openapi.yaml", "prisma/schema.prisma"]
    capabilities: [filesystem:rw, github:pr:open, postgres:read]

  - id: frontend
    role: Senior Frontend Engineer
    system_prompt_file: prompts/frontend.md
    model: kimi-k2.6
    max_context_tokens: 200000
    max_output_tokens: 8000
    daily_usd_cap: 10
    owns:
      paths: ["apps/web/**"]
    capabilities: [filesystem:rw, github:pr:open, openhands:sandbox]

  - id: backend
    role: Senior Backend Engineer
    system_prompt_file: prompts/backend.md
    model: kimi-k2.6
    max_context_tokens: 200000
    max_output_tokens: 8000
    daily_usd_cap: 10
    owns:
      paths: ["apps/api/**", "packages/db/**"]
    capabilities: [filesystem:rw, github:pr:open, openhands:sandbox, postgres:rw]

  - id: devops
    role: DevOps Infrastructure Engineer
    system_prompt_file: prompts/devops.md
    model: kimi-k2.6
    max_context_tokens: 200000
    max_output_tokens: 6000
    daily_usd_cap: 8
    owns:
      paths: ["ops/**", ".github/workflows/**"]
    capabilities: [filesystem:rw, github:pr:open, openhands:sandbox]

  - id: qa
    role: QA / Security / Reviewer
    system_prompt_file: prompts/qa.md
    model: kimi-k2.6
    max_context_tokens: 200000
    max_output_tokens: 6000
    daily_usd_cap: 8
    owns:
      paths: ["tests/**", "**/__tests__/**"]
    capabilities: [filesystem:read, github:pr:review, openhands:sandbox]
YML
fi
checkpoint_record L4_MULTI_AGENT agents-registry-ready passed "$AGENTS_CFG"

# 2. orchestrator compose (LangGraph supervisor + console UI)
ORCH_IMAGE="${ORCHESTRATOR_IMAGE:-ghcr.io/eternalnumb/aiteam-orchestrator:0.1.0}"
if [[ ! -f "$ORCH_COMPOSE" ]]; then
  cat > "$ORCH_COMPOSE" <<YML
name: aiteam-orch
networks:
  aiteam_internal:
    external: true
  aiteam_edge:
    external: true
services:
  orchestrator:
    image: ${ORCH_IMAGE}
    container_name: aiteam-orchestrator
    pull_policy: missing
    environment:
      LITELLM_BASE_URL: http://aiteam-litellm:4000
      LITELLM_MASTER_KEY: \${LITELLM_MASTER_KEY}
      AGENT_KEYS_FILE: /secrets/agent-keys.json
      AGENTS_CONFIG: /config/agents.yaml
      POSTGRES_URL: postgresql://postgres:\${POSTGRES_PASSWORD}@aiteam-postgres:5432/orchestrator
      REDIS_URL: redis://:\${REDIS_PASSWORD}@aiteam-redis:6379/0
      QDRANT_URL: http://aiteam-qdrant:6333
      OPENHANDS_URL: http://aiteam-openhands:3000
      EMBEDDING_URL: http://aiteam-tei:8080
      AUTO_APPROVE_LOW_RISK: \${AUTO_APPROVE_LOW_RISK:-false}
    volumes:
      - ${AITEAM_ROOT}/secrets:/secrets:ro
      - ${AITEAM_ROOT}/ops/orchestrator:/config:ro
    ports: ["8000:8000"]
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- http://localhost:8000/healthz | grep -q ok || exit 1"]
      interval: 10s
      timeout: 5s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal, aiteam_edge]
YML
fi
checkpoint_record L4_MULTI_AGENT orchestrator-compose-ready passed "$ORCH_COMPOSE"

log_step "docker compose up -d orchestrator (image: ${ORCH_IMAGE})"
( cd "$COMPOSE_DIR" && \
  env "LITELLM_MASTER_KEY=${LITELLM_MASTER_KEY}" \
      "POSTGRES_PASSWORD=${POSTGRES_PASSWORD}" \
      "REDIS_PASSWORD=${REDIS_PASSWORD}" \
      "AUTO_APPROVE_LOW_RISK=${AUTO_APPROVE_LOW_RISK:-false}" \
    docker compose -f "$ORCH_COMPOSE" up -d )

deadline=$(( $(date +%s) + 300 ))
while :; do
  state="$(docker inspect --format '{{.State.Health.Status}}' aiteam-orchestrator 2>/dev/null || echo unknown)"
  [[ "$state" == "healthy" ]] && break
  if [[ "$state" == "unknown" ]]; then
    # If the image is missing and we can't pull, surface it now.
    if ! docker ps -a --format '{{.Names}}' | grep -q '^aiteam-orchestrator$'; then
      die "orchestrator container failed to start; check 'docker logs aiteam-orchestrator' or pull ${ORCH_IMAGE}"
    fi
  fi
  (( $(date +%s) > deadline )) && die "orchestrator never became healthy"
  sleep 5
done
state_add_service orchestrator
checkpoint_record L4_MULTI_AGENT orchestrator-up passed "container healthy on :8000"

# 3. confirm all 6 agents register and report idle
registry="$(curl -fsS http://localhost:8000/agents/registry || true)"
for role in ceo architect frontend backend devops qa; do
  if echo "$registry" | jq -e --arg r "$role" '.agents[] | select(.id == $r and .status == "idle")' >/dev/null 2>&1; then
    log_ok "agent $role registered, idle"
    checkpoint_record L4_MULTI_AGENT "agent-${role}-idle" passed "registered"
  else
    log_error "agent $role NOT idle. registry payload: $registry"
    checkpoint_record L4_MULTI_AGENT "agent-${role}-idle" failed "$registry"
    exit 4
  fi
done

# 4. dispatch a noop epic round-trip to confirm the supervisor wiring is alive.
resp="$(curl -fsS -X POST http://localhost:8000/epics/dryrun \
  -H 'Content-Type: application/json' \
  -d '{"title":"orchestrator dryrun","description":"echo round-trip; no code changes"}' || true)"
if echo "$resp" | jq -e '.path[] | select(. == "ceo")' >/dev/null && \
   echo "$resp" | jq -e '.path[] | select(. == "architect")' >/dev/null; then
  log_ok "dryrun round-trip: $(jq -c '.path' <<<"$resp")"
  checkpoint_record L4_MULTI_AGENT supervisor-roundtrip passed "$(jq -c '.path' <<<"$resp")"
else
  log_error "dryrun failed: $resp"
  checkpoint_record L4_MULTI_AGENT supervisor-roundtrip failed "$resp"
  exit 5
fi

log_ok "L4_MULTI_AGENT phase script complete"
