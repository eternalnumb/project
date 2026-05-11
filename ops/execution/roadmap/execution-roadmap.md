# Execution Roadmap

> Companion to `ai-team-blueprint.md`. The blueprint says **what** to build.
> This roadmap turns it into an **ordered, validated, restartable execution
> plan**. Any agent (or human operator) MUST follow this document in order to
> drive the system from a blank VPS to a fully autonomous AI engineering team.

The runtime loop is:

```
while current_phase != DONE and not blocked:
    state    = read(PHASE_STATE.json)
    phase    = state.current_phase
    script   = phases/${phase}.sh
    snapshot = checkpoint_snapshot(pre-${phase})
    run script
    run validators/${phase}.sh
    if validator passes:
        state.completed_phases += [phase]
        state.current_phase     = next_phase_of(phase)
        write summary to summaries/${phase}-<ts>.md
    else:
        state.retry.attempts += 1
        if attempts >= max_attempts:
            rollback.sh --auto
            break
        sleep backoff_seconds
```

This is implemented by `scripts/phase-runner.sh --loop`. The state machine is
canonical; phase-runner.sh is just the driver. Any other agent (e.g. one of the
six aiteam agents) can also advance the state if it follows the same protocol.

---

## Phase index

| ID | Phase | Goal | Typical duration | Blocking? |
|----|-------|------|------------------|-----------|
| L0 | L0_FOUNDATION         | Verify host, docker, networks, .env scaffold | 1–2 min | No |
| L1 | L1_INFRASTRUCTURE     | Postgres + Redis + Qdrant + TEI (bge-m3) up | 10–20 min | No |
| L2 | L2_LLM_GATEWAY        | LiteLLM proxy + 6 per-agent virtual keys; smoke against Kimi | 5–10 min | No |
| L3 | L3_SINGLE_AGENT       | OpenHands runtime up; one agent completes a sandbox round-trip | 10–20 min | No |
| L4 | L4_MULTI_AGENT        | LangGraph orchestrator up; all 6 agents idle; dryrun supervisor routing | 5–10 min | No |
| L5 | L5_GIT_INTEGRATION    | GH App auth ok; first agent-driven PR cycle works; main protected | 10–20 min | No |
| L6 | L6_AUTONOMOUS_EPIC    | `hello-saas` epic delivered through team; one PR; CI green; **human merges** | 60–180 min | **Yes (human gate)** |
| L7 | L7_PRODUCTION_HARDENING | Observability stack; cron snapshots; rollback drill passes | 15–30 min | No |

After L7 `current_phase = DONE`. The system is now in steady state: file new
epics through the console, agents work; new phases are only added if you change
the topology (e.g. K3s migration).

---

## Phase contracts

For every phase below the format is:

* **Goal** — what must be true at the end
* **Inputs** — files / env vars / prior phases this phase requires
* **Phase script** — `scripts/phases/<id>.sh`
* **Checkpoints** — atomic units the script emits
* **Success criteria** — exactly what the validator checks
* **Failure modes** — known ways it breaks + first action
* **Retry policy** — N attempts before rollback
* **Rollback target** — what state we return to on `--auto`
* **Handoff requirement** — what the next agent MUST read

---

### L0_FOUNDATION

* **Goal.** Host has docker engine ≥24, compose plugin, jq, python3, two
  named networks (`aiteam_internal`, `aiteam_edge`), `/opt/aiteam` + `.env`
  scaffold. No services running yet.
* **Inputs.** Fresh VPS or laptop. `scripts/bootstrap.sh` must have been run.
* **Phase script.** `phases/L0_FOUNDATION.sh` — pure verification + state
  marker. Creates no services.
* **Checkpoints.**
  * `docker-installed`
  * `aiteam-root-ready`
  * `networks-ready`
  * `host-capacity` (warn-only on small hosts)
* **Success criteria.** Validator runs `docker info`, inspects both networks,
  asserts `AITEAM_ROOT`/`.env` exist.
* **Failure modes.**
  * docker daemon not running → `sudo systemctl start docker`
  * user not in `docker` group → log out / `newgrp docker`
  * `.env` missing → rerun `bootstrap.sh`
* **Retry policy.** `max_attempts = 3`, backoff `30s`.
* **Rollback target.** None — L0 is the floor.
* **Handoff requirement.** Next agent reads: `PHASE_STATE.json`, the latest
  `summaries/L0_FOUNDATION-*.md`, and `docs/agent-handoff-system.md`.

---

### L1_INFRASTRUCTURE

* **Goal.** Data plane up: Postgres 16 (3 logical DBs), Redis 7, Qdrant 1.11,
  text-embeddings-inference serving `BAAI/bge-m3`. Qdrant has collections
  `project_knowledge`, `code_chunks`, `tasks`.
* **Inputs.** L0 completed. `POSTGRES_PASSWORD`, `REDIS_PASSWORD` set in
  `.env` (the bootstrap template uses `__change_me__` placeholders; **the
  phase will refuse to run with placeholders**).
* **Phase script.** `phases/L1_INFRASTRUCTURE.sh` — writes
  `/opt/aiteam/ops/compose/infrastructure.yml` if missing, runs
  `docker compose up -d`, waits for healthchecks, creates Qdrant collections
  via REST.
* **Checkpoints.**
  * `compose-file-ready`
  * `postgres-up`, `redis-up`, `qdrant-up`, `tei-up`
  * `qdrant-collections-ready`
* **Success criteria.** All four containers `healthy`. `GET /collections/<x>`
  returns 200 with status green/yellow. `pg_isready` and `redis-cli ping` both
  succeed via `docker exec`.
* **Failure modes.**
  * `tei` OOM on small hosts → drop to a smaller embedding model (open
    `ADR-tei-fallback.md`) or move to a 16+G host.
  * `qdrant` port collision → another process using 6333; `docker stop` it.
  * Image pull from Docker Hub rate-limited → log in (`docker login`) or use
    a registry mirror.
* **Retry policy.** `max_attempts = 3`, backoff `30s`.
* **Rollback target.** `pre-L1-*` snapshot tag. `rollback.sh --auto` restores
  Postgres dump (none yet at L0 boundary so this is a no-op) and stops infra
  containers.
* **Handoff requirement.** Next agent additionally reads
  `/opt/aiteam/ops/compose/infrastructure.yml` and the qdrant collection list.

---

### L2_LLM_GATEWAY

* **Goal.** LiteLLM proxy reachable on `:4000`, master key works, six virtual
  keys (`agent-ceo` … `agent-qa`) exist and each has a configured daily USD
  budget, each routes `kimi-k2.6` to `https://api.moonshot.ai/v1`. Redis used
  as response cache.
* **Inputs.** L1 completed. `KIMI_API_KEY`, `LITELLM_MASTER_KEY` set.
  Optional: `BUDGET_USD_*` envs override defaults.
* **Phase script.** `phases/L2_LLM_GATEWAY.sh` — writes config, brings up
  proxy, mints keys via `POST /key/generate`, persists them in
  `/opt/aiteam/secrets/agent-keys.json` (mode 600). Runs a one-token smoke
  against the CEO key.
* **Checkpoints.**
  * `litellm-config-ready`, `litellm-compose-ready`
  * `litellm-up`
  * `agent-keys-ready`
  * `kimi-smoke`
* **Success criteria.** Validator confirms `health/liveliness`, the 6-key
  file, that *every* key returns a non-empty completion.
* **Failure modes.**
  * Kimi API returns 401 → wrong `KIMI_API_KEY`.
  * Kimi rate limit on initial smoke → backoff is built into retry policy.
  * LiteLLM DB migration failure → check that DB `litellm` exists in
    Postgres (created by L1 init script).
* **Retry policy.** `max_attempts = 3`, backoff `30s`.
* **Rollback target.** `pre-L2-*` snapshot. `rollback.sh --auto` restores
  Postgres (deletes minted-but-uncommitted keys), stops the litellm container.
  Keys file is *not* automatically deleted — review before re-running.
* **Handoff requirement.** Next agent additionally reads
  `secrets/agent-keys.json` (do not log it) and confirms key count = 6.

---

### L3_SINGLE_AGENT

* **Goal.** OpenHands runtime image pulled, container healthy on `:3001`,
  sandbox runtime image present, architect agent answers a ping through
  LiteLLM. This validates the *plumbing*: one agent → proxy → Kimi →
  response, end-to-end inside the cluster.
* **Inputs.** L2 completed. `architect` virtual key in `agent-keys.json`.
* **Phase script.** `phases/L3_SINGLE_AGENT.sh` — writes
  `/opt/aiteam/ops/compose/openhands.yml`, pulls
  `docker.all-hands.dev/all-hands-ai/openhands:0.36`, brings it up bind-mounted
  to the host docker socket (needed to spawn the sandbox child container).
* **Checkpoints.**
  * `openhands-compose-ready`
  * `openhands-up`
  * `architect-ping-success`
* **Success criteria.** `aiteam-openhands` healthy, `/api/health` 200,
  sandbox image at least listed in `docker images`, architect via LiteLLM
  returns a non-empty completion.
* **Failure modes.**
  * Image pull stalls — first run pulls ~3GB; raise `max_attempts` to 5 in
    state file before re-running.
  * Sandbox cannot reach docker socket — verify
    `-v /var/run/docker.sock:/var/run/docker.sock` and that the host docker
    group GID matches.
  * Network from sandbox to LiteLLM fails — `aiteam_internal` must be
    `external: true` in the compose file (it is).
* **Retry policy.** `max_attempts = 3`, backoff `60s` (image pulls are slow).
* **Rollback target.** `pre-L3-*` snapshot. `rollback.sh --auto` removes the
  openhands container; data is ephemeral.
* **Handoff requirement.** Next agent additionally reads
  `/opt/aiteam/openhands-state/` (event logs) and verifies the architect key
  has not blown its daily cap.

---

### L4_MULTI_AGENT

* **Goal.** LangGraph orchestrator container (`aiteam-orchestrator`) up on
  `:8000`. All six agents register against `/agents/registry` with
  `status: idle`. A dryrun epic round-trips through the CEO and Architect
  nodes without invoking any expensive coding action.
* **Inputs.** L3 completed. `agents.yaml` registry (auto-generated if absent).
  `ORCHESTRATOR_IMAGE` env (default
  `ghcr.io/eternalnumb/aiteam-orchestrator:0.1.0` — push your own to that
  tag before running, or override the env var).
* **Phase script.** `phases/L4_MULTI_AGENT.sh` — writes config + compose,
  brings up orchestrator, hits `/agents/registry`, calls `/epics/dryrun`.
* **Checkpoints.**
  * `agents-registry-ready`, `orchestrator-compose-ready`, `orchestrator-up`
  * `agent-{ceo,architect,frontend,backend,devops,qa}-idle`
  * `supervisor-roundtrip`
* **Success criteria.** Six idle agents + dryrun path contains `"ceo"` and
  `"architect"`.
* **Failure modes.**
  * `ORCHESTRATOR_IMAGE` not pullable → build locally first
    (`docker build -t … ops/orchestrator`), then re-run.
  * Agent registry empty → orchestrator could not read
    `/secrets/agent-keys.json`; check the bind mount and file mode (600 with
    container user readable).
  * Dryrun never returns → orchestrator deadlock; look at
    `aiteam-orchestrator` logs for retry loops.
* **Retry policy.** `max_attempts = 3`, backoff `30s`.
* **Rollback target.** `pre-L4-*` snapshot. `rollback.sh --auto` stops the
  orchestrator; agents.yaml is preserved.
* **Handoff requirement.** Next agent reads `agents.yaml`, the registry
  response cached at `summaries/L4_MULTI_AGENT-*.md`, and confirms no
  agent is in `running` state (otherwise: a stale task is in-flight).

---

### L5_GIT_INTEGRATION

* **Goal.** Orchestrator can mint a GitHub App installation token, clone
  `eternalnumb/project`, and drive the built-in `git_smoke` task: it creates
  a throwaway branch, opens a PR, asks the QA agent to review, closes the
  PR (does not merge). After this phase, `main` is verified to be protected.
* **Inputs.** L4 completed. GitHub App created + installed on the repo.
  `GITHUB_APP_ID`, `GITHUB_APP_INSTALLATION_ID`,
  `GITHUB_APP_PRIVATE_KEY_PATH` (default `/opt/aiteam/secrets/github-app.pem`,
  mode 600), `GITHUB_REPO` (default `eternalnumb/project`).
* **Phase script.** `phases/L5_GIT_INTEGRATION.sh` — drives the orchestrator
  HTTP API for the entire cycle. No direct `git` commands here; the
  orchestrator is the only thing that talks to GitHub from this point.
* **Checkpoints.**
  * `github-app-auth`
  * `repo-cloned`
  * `agent-pr-cycle`
  * `main-branch-protected`
* **Success criteria.** Token mint OK, clone yields a HEAD SHA, smoke PR URL
  emitted by orchestrator, branch protection on `main` requires ≥1 PR review.
* **Failure modes.**
  * GH App not installed on the repo → install at
    `https://github.com/apps/<your-app>/installations/new`.
  * Private key file mode 644 instead of 600 → fix permissions; orchestrator
    refuses to read insecure key files.
  * `main` protection weak → fix once with `gh api -X PUT
    /repos/${REPO}/branches/main/protection -F
    required_pull_request_reviews.required_approving_review_count=1`,
    or accept the recorded `known_issue` and re-run.
* **Retry policy.** `max_attempts = 3`, backoff `60s`.
* **Rollback target.** `pre-L5-*` snapshot. `rollback.sh --auto` does NOT
  delete the smoke PR (orchestrator already closed it); the GitHub side
  is intentionally not rolled back.
* **Handoff requirement.** Next agent reads the smoke PR URL, the
  orchestrator's `/github/branch-protection` response cached in the summary,
  and confirms no other agent-opened PRs are still in `open` state.

---

### L6_AUTONOMOUS_EPIC

* **Goal.** First real epic (`hello-saas` — Next.js + Fastify scaffold,
  health endpoint, green CI, one PR) goes from idea → merged via the team.
  **This phase blocks on the human at the merge gate.**
* **Inputs.** L5 completed. `roadmap/seed-epic.json` (auto-generated on first
  run; you can edit it).
* **Phase script.** `phases/L6_AUTONOMOUS_EPIC.sh` — submits the epic,
  polls until the team opens a PR, then writes
  `current_phase_status=blocked_on_human` and exits 0. The validator is what
  ultimately decides completion.
* **Checkpoints.**
  * `epic-submitted`
  * `epic-pr-opened`
  * `(epic-merged — recorded by validator after human merge)`
* **Success criteria (validator).** The latest `hello-saas` epic is in state
  `merged` with a non-empty `merged_sha`, and CI is `success` on that SHA.
* **Failure modes.**
  * Team blew the wall budget without a PR → review
    `summaries/` per agent; lift `max_minutes` or split the epic.
  * Team opened a PR but CI is red → QA agent should iterate; if it loops,
    the loop_guard in the orchestrator will trip and write a `known_issue`.
  * Human never merges → not a failure; phase stays `blocked_on_human`
    indefinitely. This is intentional.
* **Retry policy.** Submit and poll are idempotent. The orchestrator de-dupes
  by epic title.
* **Rollback target.** `pre-L6-*` snapshot. `rollback.sh --auto` also
  cancels any in-flight epic via `/epics/<id>/cancel`. The PR on GitHub is
  NOT auto-closed — human reviews it.
* **Handoff requirement.** Next agent reads:
  * latest `summaries/L6_AUTONOMOUS_EPIC-*.md`
  * the `hello-saas` epic record (orchestrator `/epics/<id>`)
  * each agent's per-task summary under `summaries/agent-<role>/`
  * CI logs on GitHub for the merged SHA

---

### L7_PRODUCTION_HARDENING

* **Goal.** Observability stack (Prometheus, Grafana, Loki, Langfuse) up.
  Cron snapshot installed at `0 */6 * * *`. One rollback drill passes
  (snapshot → mutate → restore → assert equal).
* **Inputs.** L6 completed. Optional: `GRAFANA_ADMIN_PASSWORD`,
  `LANGFUSE_SECRET` in `.env`.
* **Phase script.** `phases/L7_PRODUCTION_HARDENING.sh`.
* **Checkpoints.**
  * `observability-compose-ready`, `observability-up`
  * `snapshot-cron-installed`
  * `rollback-drill`
* **Success criteria.** All four obs containers running, cron line present,
  drill checkpoint `passed`, `state.rollback_available == true`.
* **Failure modes.**
  * Prometheus scrape failures → fix targets in `prometheus.yml`.
  * Cron not installed on host (containerised /etc/cron.d) → install
    `cronie` / `cron` on the host.
* **Retry policy.** `max_attempts = 3`, backoff `30s`.
* **Rollback target.** `pre-L7-*` snapshot. `rollback.sh --auto` stops the
  observability containers; data volumes are preserved.
* **Handoff requirement.** Next agent reads Grafana dashboard IDs documented
  in `summaries/L7_PRODUCTION_HARDENING-*.md`, the rollback-drill checkpoint,
  and verifies `make health` is all-green.

---

## After DONE

* `current_phase = DONE`. Run new epics via the orchestrator console or via
  `POST /epics`. Phase-runner can be safely re-run on a cron — it will short-
  circuit at DONE.
* The same protocol governs *adding* phases later (e.g. `L8_SPLIT_VPS`,
  `L9_K3S_MIGRATION`). Append them to `PHASE_ORDER` in `lib/common.sh`, add
  a phase script and validator, advance the state.

---

## Recovery flowchart

```
                       phase-runner.sh
                              │
                              ▼
                ┌──────────────────────────┐
                │ pre-phase snapshot       │
                └──────────────┬───────────┘
                               ▼
                ┌──────────────────────────┐
        ┌───────┤ phase script (phases/*)  ├───────┐
        │       └──────────────────────────┘       │
        │       rc=0                                rc!=0
        ▼                                           ▼
┌───────────────────┐                       ┌────────────────────┐
│ validator (val/*) │                       │ record_failure     │
└────┬──────┬───────┘                       └─────────┬──────────┘
     │      │                                          │
     rc=0   rc!=0                              attempts<max?
     │      │                                  yes │   │ no
     ▼      ▼                                       ▼  ▼
mark_completed   record_failure              sleep & retry   rollback.sh --auto
advance_phase    attempts<max?                                stop & block_on_human
```

---

## Outputs the loop produces every cycle

* `logs/<phase>/<ts>.log` — verbatim stdout/stderr of the phase + validator
* `checkpoints/<phase>/<checkpoint>.json` — per-step evidence
* `summaries/<phase>-<ts>.md` — written by the agent at end of phase, format
  enforced by `summaries/TEMPLATE.md`
* `state/PHASE_STATE.json` — single source of truth, atomically updated

If any of these is missing for a phase, the *next* agent must treat the phase
as **unverified** and re-run validation before advancing.
