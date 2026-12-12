---
id: 0179
title: Drop the fixed 0.1 s snapshot sleep on non-animated page moves
owner: claude-eli worker vreader-0179 (opus)
depends-on: 0173 (same Readium vendoring; separate file, no overlap with the spread-load sleeps)
branch: task/0179-frame-ready-snapshot
---

**Source.** `docs/spikes/0173-content-anchor.md`, opportunity 3, and `docs/perf/reading-profile.md` item 6.

## Why
`PaginationView.slideToView` (`Readium/Sources/Navigator/Toolkit/PaginationView.swift`, ~lines 343-392) puts a snapshot over the screen, jumps `contentOffset`, and for non-animated moves does `try? await Task.sleep(seconds: 0.1)` before removing the snapshot, as a workaround for flashes when a web view scrolls into view (Readium issue 737). That is a flat 100 ms added to every non-animated adjacent-spread move (chapter-edge turns with animation off, link and TOC jumps to the next/previous spread). The wait should end when the new web view has actually painted, not after a guessed time.

Not in 0173's scope: this is the page-move snapshot in `PaginationView`, not the spread-load settle sleeps (0.2/0.3 s in `EPUBReflowableSpreadView`) and not the anchor.

## Do
1. Reproduce the glitch the sleep guards against (turn to the next chapter with animation off, 0.1 s sleep removed) so there is a baseline to compare with; record what it looks like (flash, blank, old page).
2. Replace the sleep with a frame-ready signal: after setting `contentOffset`, ask the target spread's web view for one `requestAnimationFrame` round trip (or two) via an `evaluateScript` that resolves in the next frame, then remove the snapshot. Add a short upper bound (e.g. 150 ms) so a stuck web view can never keep the snapshot up.
3. If the target spread has no live web view yet (still loading), keep today's behaviour for that case.
4. Leave animated slides and `fadeToView` alone.

## Acceptance
- [ ] `scripts/perf-run.sh` before/after (same sim, `PERF_RUNS` >= 5), or a turn-latency trace if perf-run does not cover this: median non-animated chapter-edge turn time, tap to new page visible. Expect about 100 ms less, report the real number.
- [ ] A scripted run of >= 50 non-animated chapter-edge turns (both directions) with no visible flash or old-page frame; note the method in the PR (frame capture or screen recording reviewed by a throwaway subagent verdict).
- [ ] Fast tests for the timeout path (frame-ready never arrives: snapshot still removed).
- [ ] Fast green. Run ReaderIntegration.
- [ ] Phone check written for Eli: with page-turn animation off, flip across several chapter boundaries both ways; no flash, and it feels snappier.
