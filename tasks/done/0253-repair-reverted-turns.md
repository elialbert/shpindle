---
id: 0253
title: Detect and repair page turns and rotations that WebKit reverts
owner: claude (coordinator t1b)
depends-on: []
branch: task/0253-repair-reverted-turns
---

# 0253 Repair reverted turns; make the reader gate reliable

## Why
0251/0252 (12-24/25) found that after a burst of instant page turns, WebKit can briefly or lastingly restore an older scroll offset: the page shown jumps back and no location change is reported (vreader-0252-report: 9/90 runs ended off target in a stress probe of 40 turns after open; 27/90 before 0252). Deploy-gate failures on main 0ff5eb8e that fit this pattern, each passing on rerun:
- `ReadiumBookmarkPageTests.testBookmarkTextFollowsItsPageThroughTurnsReflowAndJump` (turn moved the page, then nothing reported for 30 s; last location stayed page 5/73).
- `ReaderRenderRotationTests.testRapidRotationKeepsThePlaceInView` (12-25).
- `ReadiumEPUBReopenTypographyTests.testFontSizeChangeKeepsThePlaceNotThePageNumber` ("showed 40/87": a frame with the old page number mid-reflow, place kept correctly).
Eli 12-25: "do 1 and 2" (file and run this fix; make the gate reliable).

## Do
1. Reproduce each of the three with a deterministic or forced test first (reuse 0252's `willReadContentAnchor`/burst probes; force the stale offset where possible). Root-cause each; say in the report which share the revert cause.
2. Detect a revert: after a turn (tap/swipe/keyboard/programmatic) or a rotation/reflow settles, the live scroll offset must match the target page. If WebKit restored an older offset, re-apply the target (bounded, once or twice) and report the location. Never fight a real user scroll or a newer turn (generation/epoch guard).
3. Font-size "old page number" frame: don't show a page label from the old layout in the new one (hide or recompute until the reflow settles), if cheap; otherwise fix the test to assert the settled state and say why.
4. PositionTrace: log each repair as `turn-revert-repaired from=<page> to=<page> src=<turn|rotate|reflow>`.
5. Don't change turn animation or input handling beyond this.

## Done when
- Forced tests fail before, pass after. The three gate tests pass 5/5 each.
- Stress probe (40 instant turns after open, ~90 runs) ends on target every time, or report the remaining rate and cause.
- Fast, ReaderRender and ReaderIntegration pass. PERF: chapter/page turn timings main vs branch (2 runs each).
