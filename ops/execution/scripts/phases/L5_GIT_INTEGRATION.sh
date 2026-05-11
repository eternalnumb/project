#!/usr/bin/env bash
# phases/L5_GIT_INTEGRATION.sh
# Verify the GitHub App can authenticate and that the orchestrator can drive
# a full branch/commit/PR cycle. Triggers the orchestrator's built-in
# `git_smoke` task which creates a no-op PR on a throwaway branch.

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${SCRIPT_DIR}/scripts/lib/common.sh"

log_info "=== L5_GIT_INTEGRATION ==="

set -a; . "$AITEAM_ENV_FILE"; set +a

# Safe-mode short-circuit: do not open or close PRs against the live repo.
# Verify GH App auth + clone only; record an explicit checkpoint that L5 ran
# in safe mode so the validator can decide whether to accept it.
if [[ "${AITEAM_SAFE_MODE:-false}" == "true" ]]; then
  log_warn "AITEAM_SAFE_MODE=true — running L5 in read-only mode (no PR will be opened)"
  tok="$(curl -fsS -X POST http://localhost:8000/github/installation-token \
    -H 'Content-Type: application/json' \
    -d "{\"app_id\":\"${GITHUB_APP_ID:-}\",\"installation_id\":\"${GITHUB_APP_INSTALLATION_ID:-}\"}" \
    | jq -r '.token // empty' 2>/dev/null || true)"
  if [[ -n "$tok" ]]; then
    checkpoint_record L5_GIT_INTEGRATION github-app-auth passed "safe-mode: token mint ok"
  else
    checkpoint_record L5_GIT_INTEGRATION github-app-auth failed "safe-mode: token mint failed"
    exit 3
  fi
  checkpoint_record L5_GIT_INTEGRATION agent-pr-cycle skipped "safe-mode: PR cycle suppressed"
  checkpoint_record L5_GIT_INTEGRATION main-branch-protected skipped "safe-mode: protection check suppressed"
  state_set_next_action "Safe mode: L5 validated GH App only. To advance, set AITEAM_SAFE_MODE=false and re-run."
  log_ok "L5 safe-mode complete"
  exit 0
fi
[[ -n "${GITHUB_APP_ID:-}" ]]              || { log_error "GITHUB_APP_ID missing";              exit 2; }
[[ -n "${GITHUB_APP_INSTALLATION_ID:-}" ]] || { log_error "GITHUB_APP_INSTALLATION_ID missing"; exit 2; }
[[ -n "${GITHUB_APP_PRIVATE_KEY_PATH:-}" && -s "$GITHUB_APP_PRIVATE_KEY_PATH" ]] \
  || { log_error "GitHub App private key not present at $GITHUB_APP_PRIVATE_KEY_PATH"; exit 2; }
[[ -n "${GITHUB_REPO:-}" ]] || { log_error "GITHUB_REPO missing (e.g. eternalnumb/project)"; exit 2; }

# 1. ask the orchestrator to mint a fresh installation token (acts as a credential probe)
tok_resp="$(curl -fsS -X POST http://localhost:8000/github/installation-token \
  -H 'Content-Type: application/json' \
  -d "{\"app_id\":\"${GITHUB_APP_ID}\",\"installation_id\":\"${GITHUB_APP_INSTALLATION_ID}\"}" || true)"

if echo "$tok_resp" | jq -e '.token' >/dev/null 2>&1; then
  log_ok "GitHub App installation token minted (length=$(jq -r '.token | length' <<<"$tok_resp"))"
  checkpoint_record L5_GIT_INTEGRATION github-app-auth passed "installation token minted"
else
  log_error "GitHub App auth failed: $tok_resp"
  checkpoint_record L5_GIT_INTEGRATION github-app-auth failed "$tok_resp"
  exit 3
fi

# 2. ensure the orchestrator can clone the repo into the workspace bind-mount
clone_resp="$(curl -fsS -X POST http://localhost:8000/git/clone \
  -H 'Content-Type: application/json' \
  -d "{\"repo\":\"${GITHUB_REPO}\",\"into\":\"/opt/workspace/${GITHUB_REPO}\"}" || true)"
if echo "$clone_resp" | jq -e '.head_sha' >/dev/null 2>&1; then
  log_ok "clone ok at $(jq -r '.head_sha' <<<"$clone_resp")"
  checkpoint_record L5_GIT_INTEGRATION repo-cloned passed "$(jq -r '.head_sha' <<<"$clone_resp")"
else
  log_error "clone failed: $clone_resp"
  checkpoint_record L5_GIT_INTEGRATION repo-cloned failed "$clone_resp"
  exit 4
fi

# 3. run the orchestrator's `git_smoke` task — creates a branch `agent/smoke-<ts>`,
#    adds a markdown file under ops/execution/logs/git-smoke/, opens a PR, asks
#    QA agent to review, and closes the PR (does NOT merge).
smoke_resp="$(curl -fsS -X POST http://localhost:8000/tasks/git_smoke \
  -H 'Content-Type: application/json' \
  -d "{\"repo\":\"${GITHUB_REPO}\"}" || true)"

pr_url="$(jq -r '.pr_url // empty' <<<"$smoke_resp")"
pr_state="$(jq -r '.pr_state // empty' <<<"$smoke_resp")"

if [[ -n "$pr_url" && ( "$pr_state" == "open" || "$pr_state" == "closed" ) ]]; then
  log_ok "agent-driven PR cycle complete: $pr_url ($pr_state)"
  checkpoint_record L5_GIT_INTEGRATION agent-pr-cycle passed "$pr_url state=$pr_state"
else
  log_error "git_smoke task failed: $smoke_resp"
  checkpoint_record L5_GIT_INTEGRATION agent-pr-cycle failed "$smoke_resp"
  exit 5
fi

# 4. confirm CODEOWNERS / branch protection are enforced (orchestrator queries GH API)
prot_resp="$(curl -fsS http://localhost:8000/github/branch-protection?repo=${GITHUB_REPO}\&branch=main || true)"
if echo "$prot_resp" | jq -e '.required_pull_request_reviews.required_approving_review_count >= 1' >/dev/null 2>&1; then
  log_ok "main branch protection: $(jq -c '.required_pull_request_reviews' <<<"$prot_resp")"
  checkpoint_record L5_GIT_INTEGRATION main-branch-protected passed "$(jq -c '.required_pull_request_reviews' <<<"$prot_resp")"
else
  log_warn "main branch protection looks weak: $prot_resp"
  state_add_known_issue "L5-weak-protection" "high" \
    "main is not protected by 1+ required PR reviews" \
    "Run: gh api -X PUT /repos/${GITHUB_REPO}/branches/main/protection -F required_pull_request_reviews.required_approving_review_count=1" \
    "$ACTIVE_LOG_FILE"
  checkpoint_record L5_GIT_INTEGRATION main-branch-protected failed "weak protection"
  exit 6
fi

log_ok "L5_GIT_INTEGRATION phase script complete"
