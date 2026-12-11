---
id: 0136
title: run-tests watchdog test hardening
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0136-watchdog-test-hardening
---

# 0136 — run-tests watchdog test hardening (from #123 / 0112)

Owner: Sonnet. Test/script-only. Small PR.

## Problem
In `scripts/__tests__/run-tests-watchdog.test.sh`, `early_case` cancels without first
requiring the runner's PID tag. If `wait_tag` times out (the runner never spawned),
the case still passes and the suite prints ALL PASS.

## Fix
- `early_case` must fail when `wait_tag` times out: require the PID tag before
  cancelling, like `cancel_case` does.
- Add a negative check (e.g. a stub runner that never spawns) proving the suite now
  fails in that situation.
- Remove the dead "iPhone 17 Pro" simulator boot fallback in `scripts/run-tests.sh`
  if it is unreachable (confirm first; keep it if any path still uses it and say why).

## Acceptance
- `bash scripts/__tests__/run-tests-watchdog.test.sh` passes on the mini; the negative check fails as intended.
- Fast plan still green. Report in `.task-report.md`.
