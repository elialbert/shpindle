---
id: 0172
title: Annotation-sync perf and device-library race leftovers
owner: claude-opus (worker vreader-0172)
depends-on: 0117
branch: task/0172-sync-perf-races
---

Deferred P2s from #105 (0095) and #132 (0125), still unverified on main after the 0143/0147 sweeps. Depends on 0117 (rebrand) only to avoid conflicting renames; do not start before it merges. Verify each item on origin/main first and report which are already fixed.

## Do
1. `PersistenceActor+ShpindexAnnotations.swift`: pull/snapshot apply fetches per row (N+1, including ink tombstones). Prefetch per batch into a dictionary. `claimAnnotationOpsForPush` and `annotationQueueCounts` refetch all states on each of up to 8 push rounds; fetch once per pass.
2. Spec §9: on `epoch_changed`, re-queued edits should use base_rev 0 (currently the snapshot rev); on tenant change delete the synced rows of evicted books (currently kept). Fix or document as owner-may-flip with a test.
3. `ShpindexDeviceLibrary.swift:~248`: the manual-intent sync gate misses a pass scheduled by `requestReconcile()` before `activePass` is set. Close the window. Make `ShpindexDeviceLibraryTests.swift:~415` actually hold a POST in flight (suspended transport, latch on entry).
4. `ShpindexLibraryTests.swift:~411`: wait on a transport-entry latch before the test inserts the readable copy (flake).
5. Verify the 0145 follow-up: a sync with 500+ pending records may starve later claims. Reproduce it with a test first; fix it if it's real, otherwise report that it isn't.

## Acceptance
- [ ] Tests red-first for items 2 and 3 (race test deterministic, no sleeps, no synthetic CPU load).
- [ ] A unit test with a counting store proves item 1 does O(1) fetches per batch (assert fetch count, not timing).
- [ ] Fast plan green on the mini; no phone check needed (sync-internal), but run a manual sign-in + sync against the dev stack if the worker has creds out-of-band.
