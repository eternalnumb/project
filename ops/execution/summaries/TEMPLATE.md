# Handoff Summary — {PHASE_ID} — {ISO_TIMESTAMP}

> Required at the end of every phase run, every long agent session, and every
> human intervention. The next agent **must** read the most recent summary for
> each completed phase before acting. See `docs/agent-handoff-system.md`.

## 1. Identity

- **Author**: `agent-id` or `human:<github-handle>`
- **Phase**: `L?_NAME`
- **Run started**: `ISO8601`
- **Run ended**: `ISO8601`
- **Duration**: `Xm`
- **Wall-clock cost (USD)**: `0.00`

## 2. State diff

What changed in `PHASE_STATE.json` compared to the previous summary:

```diff
- "current_phase": "L0_FOUNDATION"
+ "current_phase": "L1_INFRASTRUCTURE"
- "completed_phases": []
+ "completed_phases": ["L0_FOUNDATION"]
+ "active_services": ["docker"]
+ "last_successful_checkpoint": "L0:docker-installed"
```

## 3. What was done (chronological)

1. ...
2. ...
3. ...

## 4. What works (verified evidence)

| Check | Command | Expected | Got |
|-------|---------|----------|-----|
| Docker installed | `docker --version` | Docker version >= 24 | `Docker version 25.0.3` |
| Compose plugin | `docker compose version` | v2.x | `Docker Compose version v2.24.5` |

## 5. What broke / what is fragile

- ...
- (none) — leave empty list, do not omit the section

## 6. Open questions for the next agent

- ...

## 7. Files touched

```
ops/execution/state/PHASE_STATE.json
ops/execution/logs/L0_FOUNDATION/2026-05-11T16:00:00Z.log
ops/execution/checkpoints/L0/docker-installed.json
```

## 8. Next action (must be copy-pasteable)

```bash
cd /opt/aiteam/ops/execution
make run                       # or: ./scripts/phase-runner.sh
```

## 9. Rollback contract

- Snapshot tag: `pre-L1-2026-05-11T16-00-00Z`
- Restore command: `./scripts/rollback.sh --to-checkpoint L0:docker-installed`
- Risk if not rolled back: `none` / `partial /var/lib/docker state remains`

## 10. Postmortem (only if anything failed)

- **What failed**: ...
- **Root cause**: ...
- **Detected by**: validator / healthcheck / human / log alert
- **Permanent fix proposed**: open ADR ADR-XXX in `ops/memory/adr/`
