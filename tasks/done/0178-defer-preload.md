---
id: 0178
title: Load preloaded neighbour spreads after the current page shows
owner: claude-eli worker vreader-0178 (opus)
depends-on: 0173 (touches Readium spread load; rebase on it, do not touch the settle sleeps)
branch: task/0178-defer-preload
---

**Source.** `docs/spikes/0173-content-anchor.md`, opportunities 5 and 10.

## Why
`EPUBNavigatorViewController.Configuration` defaults to `preloadPreviousPositionCount: 2` and `preloadNextPositionCount: 6` (lines ~79-121; used at ~553 to build the `PaginationView`). Each preloaded neighbour is its own WebContent document that also loads the 96 KB `readium-reflowable.js`, and they start right behind the current spread, competing with it for the WebContent process and the main thread during open. Estimate 100-300 ms on device; unmeasured. Neighbours are also laid out under whatever settings are current at load, so a late settings or typography change relayouts them.

Not in 0173's scope: this changes when neighbours load, not how the current spread is placed.

## Do
1. Measure first: with `scripts/perf-run.sh` (and the Readium open patch `scripts/perf-readium-open.patch` if useful) record time to first location with the current defaults, plus the time at which each neighbour finishes loading.
2. In `PaginationView` (`Readium/Sources/Navigator/Toolkit/PaginationView.swift`), load only the current spread until it reports it is shown, then load neighbours: next first, then previous, one at a time (or idle-scheduled), instead of all at once. Keep the counts configurable, and keep any existing app overrides working.
3. Page turns that outrun the preload must still work: if the user turns before the neighbour is loaded, load it on demand with no blank page and no regression in the slide animation.
4. Neighbours must pick up the current typography/theme when they load, not an earlier one (check after a font-size change right after open).
5. Check memory: after deferring, resident WebContent count should not exceed today's steady state.

## Acceptance
- [ ] `scripts/perf-run.sh` before/after, same sim, `PERF_RUNS` >= 5: median navigator-to-first-location and first-shown-page, reported in the PR. Also report the first forward turn latency right after open (fast-turning case) so deferral isn't hiding a regression.
- [ ] Fast tests for the load-order logic (current first, then next, then previous; on-demand load when turning early).
- [ ] No white/blank page when turning immediately after open, in either direction, including across a chapter boundary (UI test or documented manual run).
- [ ] Fast green. Run ReaderIntegration.
- [ ] Phone check written for Eli: open a book, immediately swipe forward and back several times, and cross a chapter edge quickly; no blank pages, open feels the same or quicker.
