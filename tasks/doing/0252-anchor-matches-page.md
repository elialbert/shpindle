---
id: 0252
title: Never save a content anchor from a different page than the saved progression
owner: claude (coordinator t1b)
depends-on: []
branch: task/0252-anchor-matches-page
---

# 0252 Saved anchor must match the saved page

## Why
The 12-24 deploy gate (after #259) failed `ReadiumEPUBReopenPageTests.testReopeningRepeatedlyLandsOnTheSamePage` and `ReadiumEPUBReopenStaleFitTests.testReopeningShowsOnlyTheSavedPageAndItsInk`: left on page 41/87, saved p=0.459770 (right) but anchor=697 (page 2, wrong); every reopen trusted the anchor and landed on page 2. 0251b's investigation (logs in the factory: vreader-0251b-report.md; summary here) found it pre-existing since content anchors (0173, #184), same on 879ca306:
- After a burst of instant page turns, the web view's scroll position can briefly jump back to an older value (seen by probe: page 40, then 160 ms later scroll read 23 with no turn; likely WebKit syncing a stale offset, inferred).
- `computeCurrentLocationAndViewport()` reads progression first, then `__vrAnchor.current()`. A jump-back between the two yields an anchor from the older page. Nothing checks they agree, and the wrong anchor stays held.
Eli 12-24: "sure keep going" (fix it). Position loss on the phone, so it matters.

## Do
1. Failing test first: in ReaderIntegration, force the jump-back with the existing `willReadContentAnchor` hook (after 40 turns, scroll to page 1 inside the hook, back to 40 in `didComputeLocation`), then assert the saved anchor is on the page shown and a reopen lands there. Must fail on current main.
2. Fix: have `__vrAnchor.current()` also return the page (or scroll offset) it read, and compare with the progression's page in `computeCurrentLocationAndViewport()`. On mismatch, drop that anchor, unstick any held anchor, and re-read a frame later (bounded retries); never save a mismatched anchor. If still mismatched, save progression only (no anchor) rather than a wrong one.
3. PositionTrace: log each discarded anchor as `anchor-mismatch anchorPage=<n> page=<n>` so Eli's phone telemetry shows how often it happens.
4. Don't change turn mechanics or restore logic beyond this check.

## Done when
- The forced test fails before, passes after; the two gate tests and `testFontSizeChangeKeepsThePlaceNotThePageNumber` pass 3/3.
- Fast, ReaderRender and ReaderIntegration pass. Report lists the mismatch rate seen in the natural burst probe (40 turns after fresh open, ~90 runs) before/after if cheap.
