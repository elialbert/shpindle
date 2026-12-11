---
id: 0149
title: Line-fit refit races after chapter turn, settings change and rotation
owner: claude-opus (worker vreader-0149)
depends-on:
branch: task/0149-line-fit-refit-races
---

## Goal
After a settings change (font size, spacing) or rotation, the page's line fit
(bottom inset that makes a whole number of lines fit) must end up correct for
the chapter the reader is actually in, within the smallest time the bridge
allows, and the rotation path must have a regression test. Today a chapter
turn while a refit is pending can leave the old fit in place, and a settings
refit that sees no mutation waits 2 s.

## Scope
1. Chapter turn during a pending delayed refit keeps the old fit.
   `ReadiumReaderCoordinator+LineFit.swift:refitLines` line ~65:
   `if delay == 0, lineFitDelayPending { return }` drops the immediate refit that
   `ReadiumReaderCoordinator.swift` ~454 (`locationDidChange` -> `refitLines()`)
   requests for the new chapter. The pending task captured `expectedHref`
   (`expectedLineFitHref`) at its start, so its bridge sample is for the OLD
   chapter and nothing re-runs for the new one until the next page change.
   Evidence still open: no code path re-queues a refit when the pending one
   finishes (`lineFitDelayPending = false` at ~123 is the only reset). Fix:
   remember that a location arrived for a different href while pending
   (or compare the href on completion) and run an immediate `refitLines()`
   once the pending one ends or is cancelled. Unit test with a fake href change.
2. Settings refit takes 2 s when no layout mutation is seen.
   `refitLines`, `timeout` = `delay > 0 ? .seconds(2) : .milliseconds(250)`
   (NOTES "0069 follow-ups": 2 s vs 0.6 s). Find out (with the existing
   `layoutPerformance` marks `lineFitStart` / `lineFitMeasured`) when a
   settings change yields no `hasLayoutChange` sample, and shorten the wait
   (e.g. fall back to the delayed pull after about 0.6 s when the bridge has
   seen no change). Measure before/after.
3. Rotation 1.5 s cap has no unit test: the `.milliseconds(1500)` then
   `.milliseconds(4500)` re-select branch in `refitLines` (afterRotation with an
   outgoing instance) is not referenced under `vreaderTests/` or
   `vreaderUITests/` (grep for `afterRotation`, `nextBridgeSample`,
   `lineFitDelayPending` returns nothing). Extract the timeout/reselect decision
   into a small pure helper and unit test the three outcomes (new instance
   arrives early, same instance still visible after 1.5 s, replacement loading).
4. Small, only if cheap: settings counter baseline can lag the page count
   (`beforePreferences` taken from the last received message, ~33 ms window),
   and a late probe from the previous book can mark the current trace
   incomplete (`probeWebFrame` called from the `defer` in `refitLines`;
   guard on the navigator/book identity).

## Out of scope
Readium fork / patches (tap-turn ~105 ms reveal, chapter snapshot sleep),
the `scrollend` bridge, open-path restore (`restoreOpenFromBridge`), position
sync, snapshot freshness (0146). No synthetic CPU stress on the mini; no
busy loops; reruns sequential via `guirun buildq`.

## Acceptance
- New unit tests for 1 and 3 fail on current origin/main and pass after.
- Fast plan green via `guirun buildq`; ReaderRender/ReadiumEPUBReopenPageTests
  not newly flaky (run the reopen class alone twice).
- For 2: before/after `lineFitStart` -> `lineFitApplied` numbers for a font-size
  change on the simulator, in the report.
- Phone check note for Eli: change font size, then immediately swipe across a
  chapter boundary; the last line should not sit cut off or loose.

## Model: claude-opus
