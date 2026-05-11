#!/usr/bin/env bash
# ops/execution/scripts/healthcheck.sh
# Quick, dependency-light health probe of every aiteam service.
# Used by validators and standalone for ops.
#
# Output:  one JSON object on stdout. Exit 0 iff every required service is healthy.
# Required services are derived from PHASE_STATE.json's .active_services.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/lib/common.sh"

ACTIVE_LOG_FILE="$(open_phase_log "healthcheck")"
export ACTIVE_LOG_FILE

OK="ok"; FAIL="fail"; SKIP="skip"

# Each probe returns one of OK / FAIL / SKIP and prints a one-line reason.
probe_docker() {
  if ! command -v docker >/dev/null 2>&1; then echo "$FAIL docker CLI not on PATH"; return; fi
  if ! docker info >/dev/null 2>&1; then echo "$FAIL docker daemon not reachable"; return; fi
  echo "$OK $(docker --version)"
}
probe_postgres() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-postgres$' || { echo "$SKIP not running"; return; }
  docker exec aiteam-postgres pg_isready -U postgres >/dev/null 2>&1 \
    && echo "$OK pg_isready" || echo "$FAIL pg_isready returned non-zero"
}
probe_redis() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-redis$' || { echo "$SKIP not running"; return; }
  docker exec aiteam-redis redis-cli ping 2>/dev/null | grep -q PONG \
    && echo "$OK PONG" || echo "$FAIL no PONG"
}
probe_qdrant() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-qdrant$' || { echo "$SKIP not running"; return; }
  curl -fsS http://localhost:6333/healthz >/dev/null 2>&1 \
    && echo "$OK /healthz 200" || echo "$FAIL /healthz not 200"
}
probe_tei() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-tei$' || { echo "$SKIP not running"; return; }
  curl -fsS http://localhost:8080/health >/dev/null 2>&1 \
    && echo "$OK /health 200" || echo "$FAIL /health not 200"
}
probe_litellm() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-litellm$' || { echo "$SKIP not running"; return; }
  curl -fsS -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-master}" \
    http://localhost:4000/health/liveliness >/dev/null 2>&1 \
    && echo "$OK /health/liveliness 200" || echo "$FAIL /health/liveliness not 200"
}
probe_langfuse() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-langfuse$' || { echo "$SKIP not running"; return; }
  curl -fsS http://localhost:3000/api/public/health >/dev/null 2>&1 \
    && echo "$OK api/public/health 200" || echo "$FAIL api/public/health not 200"
}
probe_openhands() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-openhands$' || { echo "$SKIP not running"; return; }
  curl -fsS http://localhost:3001/api/health >/dev/null 2>&1 \
    && echo "$OK api/health 200" || echo "$FAIL api/health not 200"
}
probe_orchestrator() {
  docker ps --format '{{.Names}}' | grep -q '^aiteam-orchestrator$' || { echo "$SKIP not running"; return; }
  curl -fsS http://localhost:8000/healthz >/dev/null 2>&1 \
    && echo "$OK /healthz 200" || echo "$FAIL /healthz not 200"
}

declare -A PROBES=(
  [docker]=probe_docker
  [postgres]=probe_postgres
  [redis]=probe_redis
  [qdrant]=probe_qdrant
  [tei]=probe_tei
  [litellm]=probe_litellm
  [langfuse]=probe_langfuse
  [openhands]=probe_openhands
  [orchestrator]=probe_orchestrator
)

# Required services depend on the active phase / known active services.
# By default we probe everything that PHASE_STATE.json says is "active".
REQUIRED=()
if [[ -s "$STATE_FILE" ]]; then
  mapfile -t REQUIRED < <(jq -r '.active_services[]?' "$STATE_FILE")
fi
# If nothing is marked active yet (early bootstrap), at least require docker.
[[ ${#REQUIRED[@]} -eq 0 ]] && REQUIRED=(docker)

out_json='{}'
overall_rc=0

for svc in "${!PROBES[@]}"; do
  result="$("${PROBES[$svc]}")"
  status="${result%% *}"
  reason="${result#* }"
  out_json="$(jq --arg s "$svc" --arg st "$status" --arg r "$reason" '. + {($s): {status:$st, reason:$r}}' <<<"$out_json")"

  is_required=0
  for r in "${REQUIRED[@]}"; do [[ "$svc" == "$r" ]] && is_required=1; done
  if (( is_required )) && [[ "$status" != "$OK" ]]; then
    overall_rc=1
    log_error "REQUIRED service $svc not healthy: $reason"
  fi
done

jq --arg at "$(now_iso)" --argjson rc "$overall_rc" \
  '. + {checked_at: $at, overall_rc: $rc}' <<<"$out_json"

exit "$overall_rc"
