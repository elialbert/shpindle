---
id: 0139
title: Fix the two live order-dependent test flakes
owner: claude-opus worker (mini vreader-0139)
depends-on:
branch: task/0139-live-flakes
---

# 0139 — Fix the two live test flakes (order-dependent, not load)

Owner: Opus. Test reliability. Both fail about once per full-plan run but pass when run alone:
- `ReaderRenderReadAloudTests.testFollowAlongLandsOnTheSpokenTextWithUnevenLayout` (ReaderRender plan; survived the #139 rewrite).
- `ReadiumEPUBReopenPageTests.testStaleLineFitOnFirstPageIsCorrectedWithPullProbes` (Fast plan; 0129 could not reproduce it in isolation, 15/15).

Hypothesis: this is order or shared-state dependence (simulator state, UserDefaults, cached publications, an earlier test's leftover reader, font/layout caches), not CPU load.

## Approach
- Reproduce by running the full plan, or the preceding suite plus the target, in plan order. Use `-only-testing` subsets to bisect which earlier test poisons the state.
- **Do not** use busy loops, stress tools or synthetic CPU load on the shared mini (lesson from 0123/0129). Run reruns sequentially via `guirun buildq`.
- Fix the root cause: isolate the state, or reset it in setUp/tearDown. Don't just add retries or longer timeouts. If a product race turns up, fix it and say so.

## Acceptance
- Report the reproduction recipe and the root cause for each.
- Each target test 5/5 within its full plan (or the bisected minimal ordering) after the fix.
- Fast and ReaderRender plans green. Report in `.task-report.md`.
