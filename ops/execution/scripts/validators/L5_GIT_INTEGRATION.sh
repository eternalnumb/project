#!/usr/bin/env bash
# validators/L5_GIT_INTEGRATION.sh
# Pass iff:
#  - GH App installation token can be minted
#  - Repo is cloned into /opt/aiteam/workspace
#  - A recent agent-driven PR exists (open or closed) on the configured repo
#  - main branch has required PR review protection (>= 1 reviewer)

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

set -a; . "$AITEAM_ENV_FILE"; set +a
fail=0

tok="$(curl -fsS -X POST http://localhost:8000/github/installation-token \
  -H 'Content-Type: application/json' \
  -d "{\"app_id\":\"${GITHUB_APP_ID:-}\",\"installation_id\":\"${GITHUB_APP_INSTALLATION_ID:-}\"}" \
  | jq -r '.token // empty' )"
if [[ -n "$tok" ]]; then log_ok "PASS: gh app installation token minted"; else log_error "FAIL: token mint"; fail=1; fi

if [[ -d "${AITEAM_ROOT}/workspace/${GITHUB_REPO}/.git" ]]; then
  log_ok "PASS: repo cloned under ${AITEAM_ROOT}/workspace/${GITHUB_REPO}"
else
  log_error "FAIL: repo not cloned at expected path"
  fail=1
fi

last_smoke="$(curl -fsS "http://localhost:8000/tasks/git_smoke/latest" 2>/dev/null || echo '{}')"
if echo "$last_smoke" | jq -e '.pr_url' >/dev/null 2>&1; then
  log_ok "PASS: agent-driven PR recorded ($(jq -r .pr_url <<<"$last_smoke"))"
else
  log_error "FAIL: no agent-driven PR record"
  fail=1
fi

prot="$(curl -fsS "http://localhost:8000/github/branch-protection?repo=${GITHUB_REPO:-}&branch=main" 2>/dev/null || echo '{}')"
if echo "$prot" | jq -e '.required_pull_request_reviews.required_approving_review_count >= 1' >/dev/null 2>&1; then
  log_ok "PASS: main protected by required reviews"
else
  log_error "FAIL: main not protected adequately"
  fail=1
fi

(( fail == 0 )) || exit 2
log_ok "L5_GIT_INTEGRATION validator PASSED"
