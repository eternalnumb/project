#!/usr/bin/env bash
# validators/L1_INFRASTRUCTURE.sh
# Pass iff: postgres, redis, qdrant, tei are healthy AND qdrant has the three collections.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

set -a; . "$AITEAM_ENV_FILE"; set +a

# Reuse healthcheck.sh's probes; pull-the-trigger pattern.
HEALTH_JSON="$(bash "${SCRIPT_DIR}/scripts/healthcheck.sh" || true)"
log_info "healthcheck: $(jq -c '. | {postgres,redis,qdrant,tei}' <<<"$HEALTH_JSON")"

required=(postgres redis qdrant tei)
fail=0
for s in "${required[@]}"; do
  st="$(jq -r ".[\"$s\"].status" <<<"$HEALTH_JSON")"
  if [[ "$st" != "ok" ]]; then log_error "FAIL: $s status=$st"; fail=1; else log_ok "PASS: $s"; fi
done

for col in project_knowledge code_chunks tasks; do
  if curl -fsS "http://localhost:6333/collections/${col}" | jq -e '.result.status == "green" or .result.status == "yellow"' >/dev/null 2>&1; then
    log_ok "PASS: qdrant collection $col present"
  else
    log_error "FAIL: qdrant collection $col missing/red"
    fail=1
  fi
done

(( fail == 0 )) || exit 2
log_ok "L1_INFRASTRUCTURE validator PASSED"
