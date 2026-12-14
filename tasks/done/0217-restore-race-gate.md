---
id: "0217"
title: Fix ReaderRender restore race (book opens at chapter1 page 1)
owner: claude (vreader-0217 worker, mini)
depends-on: ""
branch: task/0217-restore-race-gate
difficulty: hard
---
# 0217: restore-race-gate

## Problem
Since about 12-13, the ReaderRender deploy gate (render-then-deploy on the mini) fails on main (887d53e9 and its parent 1928f52f). In 3-6 of 42 tests per run, the book opens at chapter1 page 1 instead of its saved place, and position is lost across rotation and taps. Different tests fail each run, and they fail serially as well as in parallel (also on an erased sim), so this is an app race, not factory load.

## History
Last gate pass: 780686fc (12-13 10:09). Suspect commits: 0be0b6b9 (anchor-aware position sync), b7ad8dd1 (fast relaunch), b2a4ec79 (WebView prewarm), 1928f52f (0212 rotation reload).

## Do
1. Bisect 780686fc..887d53e9 with the ReaderRender suite (repeat runs per candidate; the failure is intermittent).
2. Find the root cause of the restore race and fix it in the app. This is a real position-loss bug, not test tuning.
3. Show the full gate (render-then-deploy's test run, parallel as configured) green on 3 consecutive runs.

## Constraints
- Don't weaken or skip tests. Keep the run-tests.sh settings.

## Done when
- [ ] Root cause identified and fixed in app code.
- [ ] Full ReaderRender gate green on 3 consecutive runs.
- [ ] Report lists: root cause, bisect result, the 3 gate runs.
