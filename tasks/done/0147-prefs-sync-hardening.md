---
id: 0147
title: Prefs sync hardening (tombstone rev, streamed size cap)
owner: claude-sonnet (worker vreader-0147)
depends-on:
branch: task/0147-prefs-sync-hardening
---

## Goal
Two remaining correctness gaps in preference sync (0111) can silently lose a user's setting change or let a hostile or buggy server make the app buffer unbounded data. Close them without changing the wire protocol.

## Scope
1. **Tombstone pruning drops revision metadata.** `ShpindexPrefsState.pruneTombstones(for:)` (vreader/Services/ShpindexPrefs/ShpindexPrefsState.swift:178) removes settled tombstone entries entirely once applied, and `replaceAll(with:epoch:)` (~:131) also drops old tombstones. The next local edit of that key then has no entry, sends `base_rev` 0, gets 409 against the server's tombstone rev, and the 409 branch of `adoptConflicts` lets the server tombstone win, so the user's edit is lost (NOTES #119 P2 r3; verified on origin/main). Fix: keep `rev` (value nil, not pending) for catalog keys after the reset is applied, while still bounding total storage (`maxEntries`); prune only entries not in the catalog or when over the bound, oldest first. A local edit after a remote delete must send `base_rev` = the tombstone rev and succeed.
2. **Response size bound applies after buffering.** `ShpindexPrefsSync.checkCommon` (ShpindexPrefsSync.swift:~446) rejects `response.body.count > maxResponseBytes` only after the transport returned the whole body (NOTES #119 P2 r2 #3; verified). Enforce while streaming: use the same bounded-read helper other Shpindex clients use if one exists (look in vreader/Services/Ink/Sync/ShpindexHTTPTransport.swift), otherwise add a `maxBytes` parameter to the transport for the prefs calls that aborts the transfer when exceeded.
3. **Crash window for pending edits (verify first).** State (pending mark, `base_rev`) and the cursor are saved via `saveState()` into UserDefaults, but the catalog value itself is written by the settings UI earlier. Check whether a crash between the two can drop an unsent edit (NOTES #119 P2 r1 #6/#7). If a real window exists and the fix is small (record pending before or in the same write as the observed change), fix it; if it needs a redesign, write the finding in the report and leave it.

## Out of scope
- Photo theme syncing without the photo; text brightness (decided never synced).
- Per-device-type scoping changes; spec changes (shpindex repo).
- Annotation and position sync (0142, 0145).

## Acceptance
- Tests in vreaderTests/Services/ShpindexPrefs (extend ShpindexPrefsSyncTests and the fake server): remote delete then local edit sends the tombstone rev and is accepted; storage stays bounded with many deleted keys; an over-size streamed body is aborted before it is fully read and surfaces `decodingError("prefs response too large")`.
- Fast plan green via `guirun buildq`.

## Model: claude-sonnet

## Outcome
Items 1-3 were already fixed by #145 / 0137 (commit 4d6d5b37); verified on origin/main.
1. Tombstone rev: `ShpindexPrefsState.prunedRevs` / `forget(_:rev:retaining:)` / `recordLocal` (ShpindexPrefsState.swift), bounded by `maxPrunedRevs`. Tests: `editAfterAPrunedRemoteDeleteSendsTheTombstonesRev`, `prunedRevsStayBounded` (ShpindexPrefsDurabilityTests).
2. Streamed cap: `ShpindexPrefsHTTP.receiveCapped` + `PrefsBodyCollector` (ShpindexPrefsSync.swift). Test: `anOversizedResponseIsRefusedWhileStreaming`.
3. Crash window: `ShpindexPrefsSync.reconcileUnrecordedEdits()` re-queues unrecorded edits on load. Tests: `aLocalEditThatNeverGotItsPendingEntryIsRequeuedAfterRelaunch` and neighbours.

PR #152 review P1 (fixed here): reconcile skipped staged keys, so an edit made while a remote value was staged and lost to a crash was overwritten by `applyStaged()`. `ShpindexPrefsState.localBaseline` (last-seen local values, saved with the state in `saveState`) now lets reconcile treat a staged key whose local value differs from both the baseline and the staged value as an unrecorded edit: it is recorded (which unstages the remote value) and queued. Test: `anEditMadeWhileARemoteValueIsStagedSurvivesACrashAndIsQueued` (paper -> staged dark -> user sepia -> crash -> relaunch keeps sepia, queues it, server ends sepia). Fast plan: 3964 tests passed.
