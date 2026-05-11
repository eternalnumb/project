#!/usr/bin/env bash
# phases/L1_INFRASTRUCTURE.sh
# Bring up the data plane: Postgres + Redis + Qdrant + TEI (bge-m3 embeddings).
# Writes /opt/aiteam/ops/compose/infrastructure.yml on the fly if missing.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L1_INFRASTRUCTURE ==="

# 0. env preflight
[[ -f "$AITEAM_ENV_FILE" ]] || die "$AITEAM_ENV_FILE missing"
# shellcheck disable=SC1090
set -a; . "$AITEAM_ENV_FILE"; set +a
[[ -n "${POSTGRES_PASSWORD:-}" && "$POSTGRES_PASSWORD" != "__change_me__" ]] || \
  { log_error "POSTGRES_PASSWORD not set in $AITEAM_ENV_FILE"; exit 2; }
[[ -n "${REDIS_PASSWORD:-}"    && "$REDIS_PASSWORD"    != "__change_me__" ]] || \
  { log_error "REDIS_PASSWORD not set in $AITEAM_ENV_FILE"; exit 2; }

COMPOSE_DIR="${AITEAM_ROOT}/ops/compose"
mkdir -p "$COMPOSE_DIR"
COMPOSE_FILE="${COMPOSE_DIR}/infrastructure.yml"

# 1. write compose file if it does not already exist (production version
#    will replace this from the repo, but the execution system can stand
#    on its own).
if [[ ! -f "$COMPOSE_FILE" ]]; then
  log_step "writing minimal $COMPOSE_FILE"
  cat > "$COMPOSE_FILE" <<'YML'
name: aiteam-infra
networks:
  aiteam_internal:
    external: true
  aiteam_edge:
    external: true
volumes:
  pg_data: {}
  redis_data: {}
  qdrant_data: {}
  tei_models: {}
services:

  postgres:
    image: postgres:16-alpine
    container_name: aiteam-postgres
    environment:
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_MULTIPLE_DATABASES: orchestrator,litellm,langfuse
    volumes:
      - pg_data:/var/lib/postgresql/data
      - ./postgres-init.sh:/docker-entrypoint-initdb.d/00-multidb.sh:ro
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres"]
      interval: 5s
      timeout: 3s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal]

  redis:
    image: redis:7-alpine
    container_name: aiteam-redis
    command: ["redis-server", "--requirepass", "${REDIS_PASSWORD}", "--appendonly", "yes"]
    volumes:
      - redis_data:/data
    healthcheck:
      test: ["CMD", "redis-cli", "-a", "${REDIS_PASSWORD}", "ping"]
      interval: 5s
      timeout: 3s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal]

  qdrant:
    image: qdrant/qdrant:v1.11.0
    container_name: aiteam-qdrant
    ports: ["6333:6333", "6334:6334"]
    volumes:
      - qdrant_data:/qdrant/storage
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:6333/healthz"]
      interval: 10s
      timeout: 5s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal, aiteam_edge]

  tei:
    image: ghcr.io/huggingface/text-embeddings-inference:cpu-1.5
    container_name: aiteam-tei
    command: ["--model-id", "BAAI/bge-m3", "--port", "8080"]
    ports: ["8080:8080"]
    volumes:
      - tei_models:/data
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:8080/health"]
      interval: 15s
      timeout: 5s
      retries: 30
    restart: unless-stopped
    networks: [aiteam_internal]
YML

  # postgres bootstrap script to create the three logical DBs
  cat > "${COMPOSE_DIR}/postgres-init.sh" <<'PG'
#!/usr/bin/env bash
set -e
IFS=',' read -ra dbs <<< "${POSTGRES_MULTIPLE_DATABASES:-}"
for db in "${dbs[@]}"; do
  psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" <<-SQL
    CREATE DATABASE $db;
SQL
done
PG
  chmod +x "${COMPOSE_DIR}/postgres-init.sh"
fi
checkpoint_record L1_INFRASTRUCTURE compose-file-ready passed "$COMPOSE_FILE"

# 2. bring services up
log_step "docker compose up -d (postgres, redis, qdrant, tei)"
( cd "$COMPOSE_DIR" && \
  env "POSTGRES_PASSWORD=${POSTGRES_PASSWORD}" "REDIS_PASSWORD=${REDIS_PASSWORD}" \
    docker compose -f "$COMPOSE_FILE" up -d ) || die "docker compose up failed"

# 3. wait for each service to be healthy (max 5 min)
deadline=$(( $(date +%s) + 300 ))
for svc in aiteam-postgres aiteam-redis aiteam-qdrant aiteam-tei; do
  log_info "waiting for $svc to become healthy..."
  while :; do
    state="$(docker inspect --format '{{.State.Health.Status}}' "$svc" 2>/dev/null || echo unknown)"
    [[ "$state" == "healthy" ]] && break
    (( $(date +%s) > deadline )) && die "$svc never became healthy"
    sleep 4
  done
  log_ok "$svc healthy"
  state_add_service "${svc#aiteam-}"
  checkpoint_record L1_INFRASTRUCTURE "${svc#aiteam-}-up" passed "container healthy"
done

# 4. create Qdrant collections used by the memory layer (idempotent)
for col in project_knowledge code_chunks tasks; do
  curl -fsS -X PUT "http://localhost:6333/collections/${col}" \
    -H 'Content-Type: application/json' \
    -d '{"vectors":{"size":1024,"distance":"Cosine"}}' >/dev/null \
    || log_info "collection ${col} already exists (ok)"
done
checkpoint_record L1_INFRASTRUCTURE qdrant-collections-ready passed "project_knowledge, code_chunks, tasks"

log_ok "L1_INFRASTRUCTURE phase script complete"
