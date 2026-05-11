# ops/execution/scripts/Makefile
# Convenience entrypoints. Real logic lives in the .sh / .py files.

SHELL := /usr/bin/env bash
EXEC_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)

.PHONY: help bootstrap run loop validate health rollback progress status doctor clean-logs

help:
	@echo "aiteam autonomous execution"
	@echo "  make bootstrap   one-shot host setup (docker, packages, .env scaffold)"
	@echo "  make run         run ONE phase, exit"
	@echo "  make loop        run phases until DONE / failure / human gate"
	@echo "  make validate    re-validate the current phase"
	@echo "  make health      probe all aiteam services, exit non-zero if any required service is down"
	@echo "  make rollback    auto-rollback to last successful checkpoint"
	@echo "  make progress    pretty-print PHASE_STATE + write summaries/PROGRESS.md"
	@echo "  make status      same as progress, JSON output"
	@echo "  make doctor      bootstrap + health + progress (safe to re-run)"
	@echo "  make clean-logs  remove all logs/ (keeps state and summaries)"

bootstrap:
	@bash $(EXEC_ROOT)/scripts/bootstrap.sh

run:
	@bash $(EXEC_ROOT)/scripts/phase-runner.sh

loop:
	@bash $(EXEC_ROOT)/scripts/phase-runner.sh --loop

validate:
	@bash $(EXEC_ROOT)/scripts/validate-phase.sh

health:
	@bash $(EXEC_ROOT)/scripts/healthcheck.sh | jq .

rollback:
	@bash $(EXEC_ROOT)/scripts/rollback.sh --auto

progress:
	@python3 $(EXEC_ROOT)/scripts/progress-tracker.py --write-md

status:
	@python3 $(EXEC_ROOT)/scripts/progress-tracker.py --json

doctor: bootstrap
	@bash $(EXEC_ROOT)/scripts/healthcheck.sh | jq . || true
	@python3 $(EXEC_ROOT)/scripts/progress-tracker.py --write-md

clean-logs:
	@rm -rf $(EXEC_ROOT)/logs/* && echo "logs cleared"
