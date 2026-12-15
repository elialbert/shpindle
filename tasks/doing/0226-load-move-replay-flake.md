---
id: 0226
title: Fix or de-flake ReadiumLoadMoveReplayTests move-vs-replay
owner: claude (worker vreader-0226)
depends-on: none
branch: task/0226-load-move-replay-flake
---

# 0226 `ReadiumLoadMoveReplayTests.testAMoveDuringTheLoadsOwnMoveIsNotUndoneByTheReplay`

## Why (2026-12-15)
Found by the 0225 worker while running the deploy gate (scripts/deploy-gate.sh): ReaderIntegration
failed on this test with "the load's replay undid the newer move: at 0.3". Alone on the mini it
failed 2 of 3 runs on base a4b805d7 and 3 of 5 overall at host load 33-67. Test added in 0212
(#220, 1928f52f). It blocks the phone deploy gate (main carries 0222 + 0224 undeployed).
Same playbook as 0221/0225 (Eli 12-14: "make the test less flaky first").

## Work
- First decide: real race in the 0212 load-replay logic (a newer user move undone by the load's
  own replay), or a test-timing artefact? Failing 60% alone suggests it may be real.
- If real: fix the product race (position loss is never skippable), keep the test, show it passes
  10x under load.
- If test-only: wait on the event the test means, not a longer timeout; show it still fails when
  the replay-guard is removed, then revert.
- Add nothing to Known flaky tests unless the fix is impossible.

## Tests
- The test alone 10x on the mini under load; Fast plan; the full deploy gate 2x green.
