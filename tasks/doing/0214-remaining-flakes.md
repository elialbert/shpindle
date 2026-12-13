---
id: "0214"
title: Reproduce and fix the remaining full-plan test flakes
owner: claude (vreader-0214 worker, mini)
depends-on: ""
branch: task/0214-remaining-flakes
difficulty: Opus (race reproduction under full-plan ordering)
---
# 0214: remaining flakes that only show in full-plan runs

## Why
After 0207 (deflake CI) these still flaked in gate/CI runs and pass alone (NOTES 12-11..12-13): ReaderRenderReadAloudTests.testFollowAlongLandsOnTheSpokenTextWithUnevenLayout; ReadiumEPUBReopenPageTests.testStaleLineFitOnFirstPageIsCorrectedWithPullProbes; ReaderRenderFrameTests.testBackgroundRotationAndFontSizeKeepThePlace and testColdOpenAndReopenShowOnlyTheInkPage; ReaderIntegration testFontSizeChangeKeepsThePlaceNotThePageNumber; ReaderRender testKilledRightAfterTurningForwardReopensOnTheNewPage; ReadiumOverlapFXLHitTestTests.textTapInTheResourceIframe (unbounded yield loop); ContentAnchorScriptTests/SettingsRootTests under load. Each failed gate or CI run costs a rerun and ~15 min.

## Do
0. **Priority: ShpindexPrefsE2ETests `phoneToTabletRoundTrip`** fails deterministically on main, including before 0210: the `reader.font_size` pref row is missing. Find out whether this is a real prefs-sync bug (font size does not sync between devices) or a test problem, and fix it. If it is a real sync bug, fixing it takes priority over all the flakes below; add a regression test and run it against the dev stack (source ~/.config/shpindex-dev/e2e-credentials.env; never print values).
1. First check which still fail on current main (recent CI/gate logs); drop any already fixed.
2. Reproduce under full-plan ordering, not synthetic CPU load (brief rule). Find the root cause in test or product code; a product race is a real bug, fix it.
3. Replace unbounded waits with bounded, condition-based ones; only add to AGENTS.md "known flaky" (with last-seen date) what cannot be fixed.

## Done when
- [ ] `phoneToTabletRoundTrip` passes; root cause (real sync bug vs test problem) stated in the report.
- [ ] Each listed flake is fixed, shown not to reproduce in N full-plan runs, or documented with root cause.
- [ ] Any product race found is fixed with a test.
- [ ] Fast + ReaderRender green.
