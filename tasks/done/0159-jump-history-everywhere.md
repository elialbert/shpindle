---
id: 0159
title: Back/forward history for every jump (search, annotations, bookmarks, sync), persisted per book
owner: claude-opus-5.5 (worker vreader-0159)
depends-on: none
branch: task/0159-jump-history-everywhere
---

## Goal
Eli 2026-12-11 (important): "if i change a page in the book im reading by hitting a search
result, or annotation or anything else, i need that back forward history stack starting.
operationally speaking it should be as hard as possible to lose ones place."

Today `ReadiumLinkHistory` only records `.link`, `.contents` and cross-chapter `.scrubber` jumps.
Everything routed as `ReadiumJumpSource.other` (search results, highlight/note/annotation
lists, bookmarks, ink, sync-driven position jumps, debug/agent jumps…) is not recorded, and
history is `reset()` on every book open (`ReadiumEPUBHost+Navigation.swift:111`,
`ReadiumEPUBHost+Body.swift:384`).

Do:
1. Give every user-visible jump a named source (search, annotation/highlight, bookmark, ink,
   sync/remote position, etc.) and record history for all of them. Only ordinary page turns,
   in-chapter scrubbing and read-aloud follow stay unrecorded (read-aloud keeps its current
   recordDeparture behavior).
2. Persist each book's back/forward stacks (locators, cap 50) so they survive leaving the book,
   app relaunch and force-quit. Restore them on open instead of resetting.
3. A sync/remote position change that moves the reader must push the old spot onto back, so
   "the other device moved me" is always one tap from undo.
4. Back/forward controls appear whenever history is non-empty (existing
   `ReaderLinkHistoryControls`). Optional: a short "Back to p. N" affordance right after a jump.
5. PDF reader: same behavior if it has jump paths (search, annotations, outline); if PDF has no
   history today, add it with the same model (shared type if reasonable).

Small design calls are owner-may-flip; record them in the report.

## Acceptance
- [x] Unit tests: each jump source records; page turns don't; dedupe of same-place; cap 50;
      persistence round-trip; restore on reopen; sync jump records.
- [x] UI test or sim run: search → result → Back returns to the exact prior spot; same for an
      annotation list jump; history survives closing and reopening the book.
- [x] Fast + Render plans green; no change to open/turn timings beyond noise.
      (perf-run.sh main vs branch, 5 runs: opens and turns within noise; scrubber
      jump median +11 ms, 31 -> 42 ms. Numbers are in the 0159 report.)
