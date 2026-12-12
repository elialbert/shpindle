---
id: 0177
title: Cache publication positions per book (faster open)
owner: claude opus worker vreader-0177 (coordinator t1b)
depends-on: 0173 (only for a clean merge of Readium/ and the open path; no code dependency)
branch: task/0177-positions-cache
---

**Source.** `docs/spikes/0173-content-anchor.md`, opportunity 4, and `docs/perf/reading-profile.md` item 1.

## Why
`EPUBNavigatorViewController.initialize()` (`Readium/Sources/Navigator/EPUB/EPUBNavigatorViewController.swift`, ~line 417) awaits `loadPositionsByReadingOrder()` before it even builds the `PaginationView`. For an EPUB that parses and measures every resource, on every open. It is the biggest single block in the ~2.7-3.2 s from navigator to first location, estimated at 300-800 ms (needs a device trace to confirm). Positions depend only on the book's bytes, so they can be cached per book fingerprint, which the app already uses as the book key. The app also calls `publication.positionsByReadingOrder()` separately (`ReadiumEPUBHost+Ink.swift:185`, `+PageMap`), so those reads should share the cache.

Not in 0173's scope: this is about open time of the positions list, not the anchor, save/restore/sync, the 0.2/0.3 s settle sleeps or the position glue.

## Do
1. Trace first: add timing around `loadPositionsByReadingOrder()` (DEBUG perf log, same format as the existing open trace) and record the cold number on a large fixture in the PR.
2. Add a small on-disk cache (Caches dir, JSON or plist) of `[[Locator]]` keyed by book fingerprint + a cache version + the Readium version. Read it when present and skip the service call; write after a miss, off the main actor. A corrupt, short or mismatched file is a miss, never an error.
3. Invalidate on book replace/re-import (fingerprint changes anyway) and when the version constant changes. Never serve a cache for a different fingerprint.
4. Route the app's other `positionsByReadingOrder()` callers through the same cache.
5. Keep the position numbering identical: a test builds positions fresh and from cache and asserts equality for the perf fixture and one small book.

## Acceptance
- [ ] `scripts/perf-run.sh` before/after on the large fixture, same simulator, `PERF_RUNS` >= 5: median navigator-to-first-location (cold-miss run and warm-hit run) reported in the PR, with the positions step shown separately. Expect warm hit to drop by the positions cost.
- [ ] Fast tests: cache hit equals fresh result; corrupt file falls back; different fingerprint misses; version bump misses.
- [ ] Page numbers, progress scrubber and saved positions unchanged on a book opened before and after (no renumbering).
- [ ] Fast green. Run ReaderIntegration (reader open path is touched).
- [ ] Phone check written for Eli: open a large book twice (first open, then reopen after force-quit); it should feel quicker the second time and show the same page count / progress.
