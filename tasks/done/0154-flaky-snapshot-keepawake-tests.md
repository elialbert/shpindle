---
id: 0154
title: Make the slow-save snapshot test and the keep-awake expiry test order/timing independent
owner: claude (coordinator t1b)
depends-on: none
branch: task/0154-snapshot-test-isolation
---

## Goal
Two unit tests fail intermittently on `main` and on unrelated PRs.

- `OpenSnapshotStoreTests.latestCaptureWinsAcrossModelsWhenAnEarlierSaveIsSlow` (from #153)
  blocks the main actor until the first save starts. Saves queue per book for the whole
  process, and a finished save needs the main actor, so a save left pending for `book:1` by
  an earlier test stalls it for the full 10 s. Give the test a book of its own.
- `KeepAwakeTests.expiryTimerFiresAndReenables` expects the expiry to land within exactly
  two `Task.yield()`s. Wait for it with a bound instead (same for
  `droppedControllerReleasesOwnership`).

Test-only; no app code changes.

## Acceptance
- [ ] Both suites pass repeatedly on the mini.
- [ ] CI green.
