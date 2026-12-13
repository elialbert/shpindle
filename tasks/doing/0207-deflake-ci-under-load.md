---
id: "0207"
title: Deflake CI tests that fail under mini load
owner: claude (coordinator t1b)
depends-on:
branch: task/0207-deflake-ci-under-load
difficulty: Sonnet (tests only)
---
# 0207: deflake the tests that fail when the mini is busy

## Why
2026-12-13: five CI flakes in one day, all unrelated to their PRs, each costing a
rerun cycle while 2-3 workers load the mini:
- ContentAnchorScriptTests.anchorFollowsItsTextToANewLayout (#203, run 49110716323)
- ContentAnchorScriptTests.combiningMarksAndEmojiRoundTrip (#205, run 49124715636)
- PaginationViewPreloadTests.failedNeighbourPreloadIsDroppedAndTheLoopGoesOn (#205, 0.04 s, loadedViews[6]==nil)
- SettingsRootTests.testSettingsRootAndCopyLogs "Copy Logs gave no feedback" (#206 run 49121248332, #205 attempt 2)

## Do
1. For each, find the timing assumption (fixed sleeps, short expectation timeouts,
   polling without a deadline, racing a WebView load) and replace it with a wait on
   the actual condition with a generous deadline. Fix the test, not app code, unless
   the test exposes a real race (then report it; fix only if small and in scope).
2. Reproduce under load first: run each test repeatedly (e.g. 20x) while stressing the
   CPU (parallel `xcodebuild test` or `yes > /dev/null` x cores) — before and after counts.
3. Anything that still can't be made reliable goes into AGENTS.md "Known flaky" with
   the reason.

## Done when
Each listed test passes 20/20 under load, or is in Known flaky with a reason.
