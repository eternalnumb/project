# `/ops/execution` — Autonomous Execution System

> The runtime that drives the AI team described in `ai-team-blueprint.md`
> from a blank VPS to a working autonomous engineering team **without
> requiring a human to read the blueprint top-to-bottom**.
>
> Place this folder at `/ops/execution/` inside `eternalnumb/project`. It is
> self-contained: state, scripts, logs, checkpoints, summaries all live here.

---

## 30-second tour

```text
ops/execution/
├── README.md                          # this file
├── roadmap/
│   ├── execution-roadmap.md           # phase contracts (L0 → L7)
│   └── seed-epic.json                 # auto-generated on first L6 run
├── state/
│   ├── PHASE_STATE.json               # single source of truth
│   └── PHASE_STATE.schema.json        # validated on every write
├── docs/
│   └── agent-handoff-system.md        # MUST READ for any new agent
├── summaries/
│   ├── TEMPLATE.md                    # mandatory format
│   └── PROGRESS.md                    # auto-written by progress-tracker.py
├── logs/<phase>/<ts>.log              # verbatim per run
├── checkpoints/<phase>/<name>.json    # per-step evidence
└── scripts/
    ├── Makefile                       # convenience entrypoints
    ├── bootstrap.sh                   # one-shot host setup (idempotent)
    ├── phase-runner.sh                # the autonomous loop
    ├── validate-phase.sh              # standalone validator
    ├── healthcheck.sh                 # probes every aiteam service
    ├── rollback.sh                    # restore last good checkpoint
    ├── progress-tracker.py            # pretty status + writes PROGRESS.md
    ├── lib/                           # shared bash helpers
    │   ├── common.sh
    │   ├── log.sh
    │   ├── state.sh
    │   └── checkpoint.sh
    ├── phases/L0_FOUNDATION.sh        # 8 phase scripts
    ├── phases/L1_INFRASTRUCTURE.sh
    ├── phases/L2_LLM_GATEWAY.sh
    ├── phases/L3_SINGLE_AGENT.sh
    ├── phases/L4_MULTI_AGENT.sh
    ├── phases/L5_GIT_INTEGRATION.sh
    ├── phases/L6_AUTONOMOUS_EPIC.sh
    ├── phases/L7_PRODUCTION_HARDENING.sh
    └── validators/L0..L7.sh           # 8 validators, 1:1 with phases
```

---

## How to run it

```bash
# on a fresh VPS, as a sudo-capable user
git clone https://github.com/eternalnumb/project.git /opt/aiteam
cd /opt/aiteam/ops/execution

# 1) one-shot host setup
make bootstrap

# 2) fill /opt/aiteam/.env (Kimi API key, GitHub App, DB passwords)
$EDITOR /opt/aiteam/.env

# 3) start the autonomous loop
make loop          # runs phases until DONE or until human gate (L6)

# 4) status / health any time
make progress
make health
```

At L6 the loop intentionally stops with `current_phase_status =
blocked_on_human`: review the agent-opened PR on GitHub, merge it, then run
`make run` again to advance.

---

## What each entry point does

| Command | What it does |
|---------|--------------|
| `make bootstrap` | Installs docker, jq, python3-jsonschema. Creates aiteam_internal/edge networks. Scaffolds `.env`. |
| `make run`       | Runs ONE phase (the current one), then exits. |
| `make loop`      | Runs phases until DONE, failure, budget exceeded, or human gate. |
| `make validate`  | Re-runs the current phase's validator. |
| `make health`    | JSON probe of every aiteam service; non-zero on any required service down. |
| `make rollback`  | Auto-rollback to the last successful checkpoint. |
| `make progress`  | Pretty status + writes `summaries/PROGRESS.md`. |
| `make status`    | JSON status (for scripts). |
| `make doctor`    | bootstrap + health + progress in sequence. |

Lower-level entrypoints (skip `make`) work too:

```bash
./scripts/phase-runner.sh                 # one phase
./scripts/phase-runner.sh --loop          # autonomous loop
./scripts/phase-runner.sh --phase L4_MULTI_AGENT    # force a phase
./scripts/phase-runner.sh --dry-run       # show, don't execute

./scripts/validate-phase.sh               # current phase
./scripts/validate-phase.sh L2_LLM_GATEWAY

./scripts/rollback.sh --auto              # last good checkpoint
./scripts/rollback.sh --to-checkpoint L1:postgres-up
./scripts/rollback.sh --snapshot pre-L4-2026-05-11T16-12-00Z
./scripts/rollback.sh --dry-run

./scripts/progress-tracker.py             # text
./scripts/progress-tracker.py --json
./scripts/progress-tracker.py --write-md
```

---

## State machine in one diagram

```
        ┌───────────────────────────────────────────────────────────────┐
        │                       phase-runner.sh                          │
        │                                                                │
        │      ┌─────────────┐    rc=0     ┌─────────────────────┐       │
        │      │ phases/Lx.sh├─────────────► validators/Lx.sh    │       │
        │      └──────┬──────┘             └──────┬──────────────┘       │
        │             │ rc!=0                     │                      │
        │             ▼                           ▼                      │
        │      record_failure                rc=0 → mark completed       │
        │      attempts++                          advance phase         │
        │      if max → rollback.sh --auto         write summary         │
        └───────────────────────────────────────────────────────────────┘
                  │                                  │
                  ▼                                  ▼
        snapshot in checkpoints/             summaries/<phase>-<ts>.md
        PHASE_STATE.failed_phases++          PHASE_STATE.completed += [Lx]
```

---

## Why this exists

The blueprint is correct but long. An operator (human or AI) shouldn't need to
read 130KB of markdown to know *what to run right now*. They should be able to:

1. `cat state/PHASE_STATE.json | jq .current_phase` — find out where we are.
2. Open the matching section in `roadmap/execution-roadmap.md` — read the
   ~50-line contract for this phase.
3. Run `make run` — get one phase forward.
4. Read `summaries/PROGRESS.md` — see the picture.

That is the value of this folder: it makes the blueprint **drivable**.

---

## Mandatory reads for any new agent

In this order, before touching anything:

1. `state/PHASE_STATE.json` (binding facts)
2. Most recent file under `summaries/` (what just happened)
3. Section in `roadmap/execution-roadmap.md` matching `current_phase`
4. Most recent file under `logs/<current_phase>/`
5. All `known_issues` in the state file
6. `docs/agent-handoff-system.md` (the protocol)

If any of those are missing the agent must run `make progress` and report a
desync rather than guess.
