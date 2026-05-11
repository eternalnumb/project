# `scripts/bootstrap/` — Self-Bootstrapping AI Operator

The top-level `scripts/bootstrap.sh` is a thin orchestrator. The real work
lives in the 9 sub-scripts inside this folder. Each one is:

* **Strictly bashed.** `set -Eeuo pipefail` + ERR trap at the top of every
  file. No silent failures.
* **Idempotent.** Re-running it must be safe — the second run is a no-op for
  steps that already succeeded.
* **Restart-safe.** A VPS reboot in the middle of any of these is recoverable
  by `./scripts/bootstrap.sh --resume`.
* **Structured logging.** Every script opens a per-run log under
  `ops/execution/logs/<phase>/<ts>.log`, mirrors to stdout with
  `[OK]/[WARN]/[FAIL]` prefixes.
* **State-aware.** Reads/writes `state/PHASE_STATE.json` through the
  `lib/state.sh` helpers — never directly.

---

## Sub-script reference

| Script | Purpose | Mutates host? | Notes |
|--------|---------|---------------|-------|
| `install-dependencies.sh` | apt/dnf install jq, curl, git, python3, python3-jsonschema, make, cron, … | yes (apt) | Detects Debian vs RHEL. |
| `setup-docker.sh` | Install Docker Engine + Compose plugin via `get.docker.com`. Add invoking user to `docker` group. Write `/etc/docker/daemon.json` (log rotation, live-restore). | yes | No-op if docker already installed. |
| `setup-networks.sh` | Create `aiteam_internal` and `aiteam_edge` docker networks. | yes | Idempotent. |
| `init-state.sh` | Create `$AITEAM_ROOT` tree, write `.env` template (mode 600), validate `PHASE_STATE.json` against the schema, ensure `logs/checkpoints/summaries` dirs exist. | yes | `--strict` fails when `.env` still has placeholders. |
| `start-infra.sh` | Drive `phase-runner.sh` until `current_phase == STOP_AT` (default L4) — brings up the data plane and stops before launching agents. | yes (containers) | Used when you want infra but not the autonomous loop. |
| `start-ai-loop.sh` | Run `phase-runner.sh --loop` in foreground or background. Persists `AITEAM_SAFE_MODE=true` if `--safe` is passed. | yes (containers, state) | `--background` writes a `runner-detached.pid` file. |
| `validate-system.sh` | Non-mutating health + state snapshot: `PHASE_STATE`, `docker ps`, `healthcheck.sh`, current-phase validator, `progress-tracker.py`. | no | Exit 0 iff all probes pass and current-phase validator (if any) succeeds. |
| `emergency-shell.sh` | Interactive operator menu: read state, view logs, exec into containers, restart services, clear known issues, manually flip status, trigger rollback (with confirm). | only on explicit choice | Default-read; mutating actions require `yes`. |
| `stop-system.sh` | `docker compose down` for every compose file under `$AITEAM_ROOT/ops/compose`. Stops straggler `aiteam-*` containers. Records `known_issue` in state. | yes (stops containers) | `--remove-volumes` also drops named volumes (confirms unless `--force`). `--kill-loop` terminates a detached `phase-runner`. |

---

## Bootstrap.sh modes (quick reference)

```bash
./scripts/bootstrap.sh                          # full pipeline (steps 1..6)
./scripts/bootstrap.sh --resume                 # restart safe; skip already-installed steps
./scripts/bootstrap.sh --safe-mode              # full pipeline, loop runs with AITEAM_SAFE_MODE=true
./scripts/bootstrap.sh --infra-only             # bring up L0..L3, stop before L4 (no agents)
./scripts/bootstrap.sh --validate               # health + state snapshot only (read-only)
./scripts/bootstrap.sh --stop                   # stop containers, keep data
./scripts/bootstrap.sh --stop --remove-volumes  # also drop volumes (confirms)
./scripts/bootstrap.sh --stop --kill-loop       # also kill detached phase-runner
./scripts/bootstrap.sh --emergency              # interactive operator console
./scripts/bootstrap.sh --dry-run                # print plan, do nothing
```

---

## Typical recipes

### A. Fresh Debian 12 VPS, end-to-end

```bash
ssh root@vps
adduser --disabled-password --gecos '' aiteam
usermod -aG sudo aiteam
su - aiteam
git clone https://github.com/eternalnumb/project.git /opt/aiteam
cd /opt/aiteam/ops/execution
./scripts/bootstrap.sh                    # 1) installs everything, starts the loop
$EDITOR /opt/aiteam/.env                  # 2) fill API keys (the loop will stop at L1)
./scripts/bootstrap.sh --resume           # 3) resume; loop will pass L1..L5
# 4) human merge required at L6 (orchestrator opens a PR)
./scripts/bootstrap.sh --resume           # 5) after merge, advance to L7
```

### B. Resume after VPS reboot

```bash
ssh aiteam@vps
cd /opt/aiteam/ops/execution
./scripts/bootstrap.sh --resume
# install steps are skipped; state is read from disk; loop continues
```

### C. Stop overnight, resume tomorrow

```bash
./scripts/bootstrap.sh --stop --kill-loop
# ...next day...
./scripts/bootstrap.sh --resume
```

### D. Something broke — investigate

```bash
./scripts/bootstrap.sh --validate
./scripts/bootstrap.sh --emergency
# inside the menu: view state, tail logs, exec into a container, restart it, ...
```

### E. Run for the day in read-only safe mode

```bash
./scripts/bootstrap.sh --safe-mode
# agents will not open PRs or run docker --build outside the sandbox; validate-only.
```

### F. Nuclear: wipe and reinstall

```bash
./scripts/bootstrap.sh --stop --remove-volumes --force
rm -rf /opt/aiteam        # only when you really mean it; this destroys ALL data
./scripts/bootstrap.sh
```

---

## Safe mode (`AITEAM_SAFE_MODE=true`)

Set by `start-ai-loop.sh --safe` or by `bootstrap.sh --safe-mode`. Persists in
`$AITEAM_ENV_FILE`. While active:

* `L5_GIT_INTEGRATION` skips `git_smoke` (no PR is opened against the repo)
  and only verifies GitHub App auth + clone.
* `L6_AUTONOMOUS_EPIC` does **not** submit the seed epic; it just records
  that safe mode prevented submission and exits successfully so the human
  can review the system state.
* The orchestrator container is started with `AITEAM_SAFE_MODE=true`; any
  task that would call `git push`, open a PR, or run `docker compose
  --build` outside the sandbox is rejected.

Flip back to live mode by editing `.env` (`AITEAM_SAFE_MODE=false`) and
running `./scripts/bootstrap.sh --resume`.

---

## What each `[OK]/[WARN]/[FAIL]` line means

* `[OK]` — step verified; idempotent re-runs treat the same precondition as
  already met.
* `[WARN]` — non-fatal. The script continued but a human should review the
  log line. Examples: low RAM, low free disk, `.env` placeholders.
* `[FAIL]` — fatal for this step. The ERR trap is about to fire; control
  returns to `bootstrap.sh` which records `next_action` in state.

---

## Logs

```
ops/execution/logs/
├── bootstrap-main/<ts>.log
├── bootstrap-deps/<ts>.log
├── bootstrap-docker/<ts>.log
├── bootstrap-networks/<ts>.log
├── bootstrap-init-state/<ts>.log
├── bootstrap-infra/<ts>.log
├── bootstrap-loop/<ts>.log
├── bootstrap-validate/<ts>.log
├── bootstrap-stop/<ts>.log
└── emergency-shell/<ts>.log
```

Every line is timestamped (ISO 8601 UTC) and tagged
(`INFO`/`STEP`/`OK`/`WARN`/`ERROR`). Same content goes to stdout (with
colour) and to the log file (without).
