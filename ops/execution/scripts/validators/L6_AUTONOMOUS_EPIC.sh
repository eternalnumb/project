#!/usr/bin/env bash
# validators/L6_AUTONOMOUS_EPIC.sh
# Pass iff:
#  - The seed epic (hello-saas) reached state == 'merged'
#  - The orchestrator reports PR was merged into the default branch
#  - CI for the merged commit is green
#
# This validator is what unblocks the human gate. Run it after merging the PR.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

set -a; . "$AITEAM_ENV_FILE"; set +a

epics="$(curl -fsS "http://localhost:8000/epics?title=hello-saas" || echo '[]')"
epic_id="$(echo "$epics" | jq -r 'sort_by(.created_at) | last | .id // empty')"
if [[ -z "$epic_id" ]]; then
  log_error "FAIL: no hello-saas epic on record"
  exit 2
fi
status="$(curl -fsS "http://localhost:8000/epics/${epic_id}" || echo '{}')"
state="$(jq -r '.state' <<<"$status")"
pr_url="$(jq -r '.pr_url // empty' <<<"$status")"
merged_sha="$(jq -r '.merged_sha // empty' <<<"$status")"

log_info "epic $epic_id state=$state pr=$pr_url merged_sha=$merged_sha"

if [[ "$state" != "merged" || -z "$merged_sha" ]]; then
  log_error "FAIL: epic not merged yet (state=$state). PR: $pr_url"
  exit 3
fi
log_ok "PASS: epic merged at $merged_sha"

ci="$(curl -fsS "http://localhost:8000/github/ci-status?repo=${GITHUB_REPO}&sha=${merged_sha}" || echo '{}')"
ci_state="$(jq -r '.state' <<<"$ci")"
if [[ "$ci_state" == "success" ]]; then
  log_ok "PASS: CI green on $merged_sha"
else
  log_error "FAIL: CI state=$ci_state on $merged_sha"
  exit 4
fi

log_ok "L6_AUTONOMOUS_EPIC validator PASSED"
