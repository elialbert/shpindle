---
id: 0161
title: Bring the ReaderRender plan well under the 900 s watchdog
owner: claude-sonnet (worker vreader-0161)
depends-on: none
branch: task/0161-render-plan-runtime
---

## Goal
The deploy gate (`render-then-deploy.sh`) runs the ReaderRender plan. On 2026-12-11 it took
880 s for 28 tests against a 900 s watchdog, so the next few render tests will start failing
deploys for time alone.

## Do
- Measure per-test durations from the xcresult; find the slow ones (cold book opens, fixed sleeps,
  repeated app launches).
- Cut the runtime with no loss of coverage: share launches/fixtures, replace fixed sleeps with
  waits on conditions, and split the plan in two if needed (both run in the gate). Do not raise the
  watchdog as the fix.
- Record before/after totals in the report.

## Acceptance
- [ ] ReaderRender total ≤ 600 s on the mini, same 28+ tests passing.
- [ ] render-then-deploy.sh still gates the deploy on every render test.
