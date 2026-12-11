---
id: 0137
title: Prefs sync durability fixes (deferred #119 P2s)
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0137-prefs-sync-durability
---

# 0137 — Prefs sync durability fixes (deferred from #119 / 0111)

Owner: Sonnet. Bug fixes in the settings-sync client (`ShpindexPrefs*`). Server unchanged.

## Bugs (from the #119 Codex reviews; deferred under the review-round cap)
1. **Tombstone pruning drops revisions** (`ShpindexPrefsState.swift` ~176). After a remote delete
   is pruned, the next local edit of that key sends `base_rev 0`, gets 409 and loses to the
   tombstone. Keep the last known rev for catalog keys (bounded storage: the catalog is small) so
   the next edit sends the right base_rev.
2. **Feed cursor commits before pref rows are durable.** The SwiftData cursor and the prefs store
   are written separately; a crash in between skips those pref changes forever. Persist the cursor
   only after the rows are saved (or in the same store/transaction).
3. **Local edit vs pending entry persisted separately.** The UserDefaults write and the pending
   upload entry are saved separately; a crash between them loses the unsent edit. Make the pending
   entry durable first (or reconcile on launch: a local value that differs from the last synced
   value without a pending entry gets re-queued).
4. **Response size bound applied after buffering.** Enforce the prefs response size cap while
   streaming (bytes delegate / `URLSession.bytes`), not after URLSession has buffered the body.

## Acceptance
- A unit test per bug that fails on main and passes after (simulate the crash windows by
  interrupting between the two writes; for 4, a stub server streaming past the cap).
- Fast plan green via `guirun buildq`. No synthetic CPU load.
- Phone check in the report: change theme on device A, delete/re-set a key, confirm it syncs to B.
- Report in `.task-report.md`.
