---
id: 0203
title: Failed position write must not restore a stale place over a newer queued write
owner: claude (worker vreader-0203)
branch: task/0203-failed-write-queue
depends-on: 0181
difficulty: Sonnet (small, exact repro given; escalate to Opus if the queue needs redesign)
---

# 0203 — Failed write recovery vs. the 0181 position-write queue

## Why
Codex re-review of PR #202 (logs/vreader-pr202-review-fixes.md), triaged to a follow-up under the 2026-12-11 round cap. 0181's fix round queued position writes in `ReadiumEPUBReaderViewModel` so they reach the store in start order, but failure recovery doesn't know about newer queued writes.

Repro (`FlakyLocatorStore` with `failingWrites: [2], holdingWrite: 2`): persist P; start and hold failing A; report B and start another background flush, which consumes B into the queue; release A and await both flushes; close. A's failure handler sees no pending locator and restores A to pending. B succeeds, but close flushes the stale A over B, so the book reopens at A.

Rare in practice (needs a local store write failure plus overlapping flushes) but it loses the newest place.

## Do
- In the failure path, only restore the failed place to pending when no newer write has been queued or reported since it started (e.g. a write generation counter).
- Regression test in `PersistenceActorShpindleLocatorTests` with the repro above; red before, green after. Keep the existing 0181 tests green (`failedWriteOfAPlaceLeftAgainIsNotWrittenLater`, `failedWriteDoesNotForgetANewerPlace`, `restoredPlaceIsNotWrittenAgain`, `returnDuringTheRetryOfAFailedPlaceIsSaved`).

## Acceptance
- [ ] New regression red before / green after; Fast green.
