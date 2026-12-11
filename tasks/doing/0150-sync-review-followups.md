---
id: 0150
title: Sync follow-ups from #150 and #151 reviews (ink baseline lookup, chunk/eviction/lifecycle tests, claim starvation)
owner: claude-sonnet (worker vreader-0150)
depends-on:
branch: task/0150-sync-review-followups
---

## Goal
Close the deferred review findings from PR #151 (0142 ink sync batch prefetch)
and PR #150 (0145 position sync hardening). Small, test-heavy cleanup.

## Scope
1. (#151 P2) `recordServerBaseline` in `PersistenceActor+InkReconcile.swift` (~line 30)
   does not use the batched page lookup; pending rows with empty stored
   fingerprints still do one fingerprint fetch each. Route it through the batch
   prefetch/cache.
2. (#151 P3) Chunk-boundary tests for 0, 400 and 401 ids, covering both the ink
   and the teammate lookups.
3. (#151 P3) The eviction test (`ShpindexInkPullBatchTests.swift` ~183) cannot catch
   a stale cache entry because eviction is its last event; add an upsert of the
   same key after eviction and assert the fresh value.
4. (#150 P3) The 500-record claim limit for position sync can starve later rows
   behind 500 persistently failing retries. Order/claim so fresh rows still make
   progress (e.g. prefer never-tried rows, or back off retried rows).
5. (#150 P3) Add a lifecycle test (and a deinit fallback if cheap) that the
   reader's flush registration is removed when the reader closes.

## Gates
- Fast plan green via guirun buildq; new tests fail with the fix reverted where applicable.
- No change to reader open path or HUD.

## Phone check
Ink sync across two devices still works; reading position syncs after a long offline stretch.
