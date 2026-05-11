#!/usr/bin/env python3
"""ops/execution/scripts/progress-tracker.py

Reads PHASE_STATE.json + summaries/ + checkpoints/ and prints a single-screen
progress report. Also writes summaries/PROGRESS.md so the next agent (and any
human) has an at-a-glance picture.

Usage:
    progress-tracker.py                 # pretty stdout
    progress-tracker.py --json          # machine-readable
    progress-tracker.py --write-md      # also (over)write summaries/PROGRESS.md
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import sys
from typing import Any

EXEC_ROOT = pathlib.Path(__file__).resolve().parents[1]
STATE_FILE = EXEC_ROOT / "state" / "PHASE_STATE.json"
SUMMARY_DIR = EXEC_ROOT / "summaries"
CHECKPOINT_DIR = EXEC_ROOT / "checkpoints"
LOG_DIR = EXEC_ROOT / "logs"

PHASE_ORDER = [
    "L0_FOUNDATION",
    "L1_INFRASTRUCTURE",
    "L2_LLM_GATEWAY",
    "L3_SINGLE_AGENT",
    "L4_MULTI_AGENT",
    "L5_GIT_INTEGRATION",
    "L6_AUTONOMOUS_EPIC",
    "L7_PRODUCTION_HARDENING",
]


def load_state() -> dict[str, Any]:
    with STATE_FILE.open() as f:
        return json.load(f)


def latest_summary_for(phase: str) -> pathlib.Path | None:
    if not SUMMARY_DIR.exists():
        return None
    candidates = sorted(SUMMARY_DIR.glob(f"{phase}-*.md"))
    return candidates[-1] if candidates else None


def latest_log_for(phase: str) -> pathlib.Path | None:
    d = LOG_DIR / phase
    if not d.exists():
        return None
    files = sorted(d.glob("*.log"))
    return files[-1] if files else None


def checkpoint_count(phase: str) -> int:
    d = CHECKPOINT_DIR / phase
    if not d.exists():
        return 0
    return len(list(d.glob("*.json")))


def render_text(state: dict[str, Any]) -> str:
    lines = []
    out = lines.append
    completed = set(state.get("completed_phases", []))
    current = state.get("current_phase", "?")
    status = state.get("current_phase_status", "?")
    overall = (
        100.0
        if current == "DONE"
        else 100.0 * len(completed) / max(1, len(PHASE_ORDER))
    )

    out(f"AITEAM execution progress — {dt.datetime.utcnow().isoformat()}Z")
    out("=" * 72)
    out(f"Current phase     : {current} ({status})")
    out(f"Completed phases  : {len(completed)} / {len(PHASE_ORDER)}  ({overall:.0f}%)")
    out(f"Active services   : {', '.join(state.get('active_services', [])) or '(none)'}")
    out(
        "Budget            : "
        f"{state['budgets']['wall_clock_minutes_spent']:.0f}/"
        f"{state['budgets']['wall_clock_minutes_cap']:.0f} min, "
        f"${state['budgets']['usd_spent']:.2f}/${state['budgets']['usd_cap']:.2f}"
    )
    out(f"Rollback available: {state.get('rollback_available')}")
    out(f"Updated by        : {state.get('updated_by')} at {state.get('updated_at')}")
    out("")
    out("Phases:")
    for p in PHASE_ORDER:
        marker = "[x]" if p in completed else ("[>]" if p == current else "[ ]")
        n_cp = checkpoint_count(p)
        summ = latest_summary_for(p)
        log = latest_log_for(p)
        meta_bits = [f"{n_cp} cp"]
        if summ:
            meta_bits.append(f"summary={summ.name}")
        if log:
            meta_bits.append(f"log={log.name}")
        out(f"  {marker} {p:<24} {'  '.join(meta_bits)}")

    issues = state.get("known_issues") or []
    if issues:
        out("")
        out("Known issues:")
        for i in issues:
            out(f"  - [{i.get('severity')}] {i.get('id')}: {i.get('summary')}")

    out("")
    out(f"Next action: {state.get('next_action')}")
    return "\n".join(lines) + "\n"


def render_markdown(state: dict[str, Any]) -> str:
    completed = set(state.get("completed_phases", []))
    current = state.get("current_phase", "?")
    status = state.get("current_phase_status", "?")

    md = []
    md.append(f"# Execution progress\n")
    md.append(f"_Generated {dt.datetime.utcnow().isoformat()}Z by progress-tracker.py_\n")
    md.append(f"- **current_phase**: `{current}` ({status})")
    md.append(
        f"- **completed**: {len(completed)} / {len(PHASE_ORDER)}"
    )
    md.append(f"- **active_services**: `{', '.join(state.get('active_services', [])) or '(none)'}`")
    md.append(
        f"- **budgets**: {state['budgets']['wall_clock_minutes_spent']:.0f} / "
        f"{state['budgets']['wall_clock_minutes_cap']:.0f} min · "
        f"${state['budgets']['usd_spent']:.2f} / ${state['budgets']['usd_cap']:.2f}"
    )
    md.append(f"- **rollback_available**: `{state.get('rollback_available')}`")
    md.append(f"- **next_action**: {state.get('next_action')}\n")
    md.append("## Phase ledger\n")
    md.append("| Phase | Status | Checkpoints | Latest summary | Latest log |")
    md.append("|-------|--------|-------------|----------------|------------|")
    for p in PHASE_ORDER:
        st = "✅ done" if p in completed else ("▶︎ current" if p == current else "· pending")
        summ = latest_summary_for(p)
        log = latest_log_for(p)
        md.append(
            f"| {p} | {st} | {checkpoint_count(p)} | "
            f"{summ.name if summ else '—'} | {log.name if log else '—'} |"
        )
    issues = state.get("known_issues") or []
    if issues:
        md.append("\n## Known issues\n")
        for i in issues:
            md.append(f"- **[{i.get('severity')}]** `{i.get('id')}` — {i.get('summary')}")
            if i.get("workaround"):
                md.append(f"  - workaround: {i['workaround']}")
            if i.get("linked_log"):
                md.append(f"  - log: `{i['linked_log']}`")
    md.append("")
    return "\n".join(md)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--write-md", action="store_true")
    args = ap.parse_args()

    if not STATE_FILE.exists():
        print(f"no state file at {STATE_FILE}", file=sys.stderr)
        return 1

    state = load_state()

    if args.json:
        summary_obj = {
            "current_phase": state.get("current_phase"),
            "current_phase_status": state.get("current_phase_status"),
            "completed_phases": state.get("completed_phases"),
            "overall_pct": round(
                100.0 * len(state.get("completed_phases") or []) / max(1, len(PHASE_ORDER)),
                1,
            ),
            "active_services": state.get("active_services"),
            "next_action": state.get("next_action"),
            "rollback_available": state.get("rollback_available"),
            "budgets": state.get("budgets"),
            "known_issues": state.get("known_issues"),
        }
        print(json.dumps(summary_obj, indent=2))
    else:
        print(render_text(state))

    if args.write_md:
        SUMMARY_DIR.mkdir(parents=True, exist_ok=True)
        target = SUMMARY_DIR / "PROGRESS.md"
        target.write_text(render_markdown(state))
        print(f"wrote {target}", file=sys.stderr)

    return 0


if __name__ == "__main__":
    sys.exit(main())
