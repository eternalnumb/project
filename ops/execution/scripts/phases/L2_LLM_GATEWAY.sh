#!/usr/bin/env bash
# phases/L2_LLM_GATEWAY.sh
# Bring up LiteLLM proxy with per-agent virtual keys and (optionally) Langfuse.
# Generates 6 virtual keys into $AITEAM_ROOT/secrets/agent-keys.json so other
# components can read them.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L2_LLM_GATEWAY ==="

set -a; . "$AITEAM_ENV_FILE"; set +a
[[ -n "${KIMI_API_KEY:-}"          ]] || { log_error "KIMI_API_KEY missing";          exit 2; }
[[ -n "${LITELLM_MASTER_KEY:-}" && "$LITELLM_MASTER_KEY" != "__change_me__" ]] \
  || { log_error "LITELLM_MASTER_KEY missing in env"; exit 2; }

COMPOSE_DIR="${AITEAM_ROOT}/ops/compose"
mkdir -p "$COMPOSE_DIR" "${AITEAM_ROOT}/secrets"

LITELLM_COMPOSE="${COMPOSE_DIR}/litellm.yml"
LITELLM_CONFIG="${COMPOSE_DIR}/litellm-config.yaml"

# 1. litellm config
if [[ ! -f "$LITELLM_CONFIG" ]]; then
  cat > "$LITELLM_CONFIG" <<YAML
model_list:
  - model_name: kimi-k2.6
    litellm_params:
      model: openai/kimi-k2.6
      api_base: https://api.moonshot.ai/v1
      api_key: os.environ/KIMI_API_KEY

  - model_name: kimi-k2.6-fallback
    litellm_params:
      model: openai/kimi-k2.6
      api_base: https://api.moonshot.ai/v1
      api_key: os.environ/KIMI_API_KEY

litellm_settings:
  drop_params: true
  num_retries: 3
  request_timeout: 600
  set_verbose: false
  cache: true
  cache_params:
    type: redis
    host: aiteam-redis
    port: 6379
    password: os.environ/REDIS_PASSWORD

general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
  database_url: postgresql://postgres:\${POSTGRES_PASSWORD}@aiteam-postgres:5432/litellm
  store_model_in_db: true
YAML
fi
checkpoint_record L2_LLM_GATEWAY litellm-config-ready passed "$LITELLM_CONFIG"

# 2. litellm compose
if [[ ! -f "$LITELLM_COMPOSE" ]]; then
  cat > "$LITELLM_COMPOSE" <<'YML'
name: aiteam-llm
networks:
  aiteam_internal:
    external: true
  aiteam_edge:
    external: true
services:
  litellm:
    image: ghcr.io/berriai/litellm:main-latest
    container_name: aiteam-litellm
    command: ["--config", "/app/config.yaml", "--port", "4000"]
    environment:
      KIMI_API_KEY: ${KIMI_API_KEY}
      LITELLM_MASTER_KEY: ${LITELLM_MASTER_KEY}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      REDIS_PASSWORD: ${REDIS_PASSWORD}
    volumes:
      - ./litellm-config.yaml:/app/config.yaml:ro
    ports: ["4000:4000"]
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- http://localhost:4000/health/liveliness | grep -q alive"]
      interval: 10s
      timeout: 5s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal, aiteam_edge]
YML
fi
checkpoint_record L2_LLM_GATEWAY litellm-compose-ready passed "$LITELLM_COMPOSE"

# 3. bring litellm up
log_step "docker compose up -d litellm"
( cd "$COMPOSE_DIR" && \
  env "KIMI_API_KEY=${KIMI_API_KEY}" "LITELLM_MASTER_KEY=${LITELLM_MASTER_KEY}" \
      "POSTGRES_PASSWORD=${POSTGRES_PASSWORD}" "REDIS_PASSWORD=${REDIS_PASSWORD}" \
    docker compose -f "$LITELLM_COMPOSE" up -d )

deadline=$(( $(date +%s) + 240 ))
while :; do
  state="$(docker inspect --format '{{.State.Health.Status}}' aiteam-litellm 2>/dev/null || echo unknown)"
  [[ "$state" == "healthy" ]] && break
  (( $(date +%s) > deadline )) && die "litellm never became healthy"
  sleep 4
done
state_add_service litellm
checkpoint_record L2_LLM_GATEWAY litellm-up passed "container healthy on :4000"

# 4. create the 6 virtual keys via the LiteLLM admin API.
#    Idempotent: if a key already exists for an alias we reuse it.
KEYS_OUT="${AITEAM_ROOT}/secrets/agent-keys.json"
if [[ -s "$KEYS_OUT" ]] && jq -e 'has("ceo") and has("architect") and has("frontend") and has("backend") and has("devops") and has("qa")' "$KEYS_OUT" >/dev/null 2>&1; then
  log_info "agent virtual keys already provisioned at $KEYS_OUT — skipping"
else
  log_step "minting per-agent LiteLLM virtual keys"
  declare -A CAPS=(
    [ceo]="${BUDGET_USD_CEO:-2}"
    [architect]="${BUDGET_USD_ARCH:-8}"
    [frontend]="${BUDGET_USD_FE:-10}"
    [backend]="${BUDGET_USD_BE:-10}"
    [devops]="${BUDGET_USD_DEVOPS:-8}"
    [qa]="${BUDGET_USD_QA:-8}"
  )
  result='{}'
  for role in ceo architect frontend backend devops qa; do
    cap="${CAPS[$role]}"
    resp="$(curl -fsS -X POST http://localhost:4000/key/generate \
      -H "Authorization: Bearer ${LITELLM_MASTER_KEY}" \
      -H 'Content-Type: application/json' \
      -d "{\"key_alias\":\"agent-${role}\",\"max_budget\":${cap},\"budget_duration\":\"daily\",\"models\":[\"kimi-k2.6\",\"kimi-k2.6-fallback\"],\"metadata\":{\"role\":\"${role}\"}}" )" \
      || die "failed to mint key for $role"
    k="$(jq -r '.key' <<<"$resp")"
    [[ "$k" == "null" || -z "$k" ]] && die "minted key for $role is empty: $resp"
    result="$(jq --arg r "$role" --arg k "$k" '. + {($r): $k}' <<<"$result")"
    log_ok "minted agent-${role} (cap \$${cap}/day)"
  done
  umask 077
  echo "$result" > "$KEYS_OUT"
  chmod 600 "$KEYS_OUT"
fi
checkpoint_record L2_LLM_GATEWAY agent-keys-ready passed "$KEYS_OUT"

# 5. smoke: a one-shot chat completion via the CEO key.
ceo_key="$(jq -r '.ceo' "$KEYS_OUT")"
resp="$(curl -fsS -X POST http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer ${ceo_key}" \
  -H 'Content-Type: application/json' \
  -d '{"model":"kimi-k2.6","messages":[{"role":"user","content":"reply with the single word: ok"}],"max_tokens":4}' \
  || true)"
if echo "$resp" | jq -e '.choices[0].message.content' >/dev/null 2>&1; then
  log_ok "Kimi smoke test via LiteLLM passed: $(jq -r '.choices[0].message.content' <<<"$resp" | tr -d '\n')"
  checkpoint_record L2_LLM_GATEWAY kimi-smoke passed "ok"
else
  log_error "Kimi smoke test failed: $resp"
  checkpoint_record L2_LLM_GATEWAY kimi-smoke failed "$resp"
  exit 3
fi

log_ok "L2_LLM_GATEWAY phase script complete"
