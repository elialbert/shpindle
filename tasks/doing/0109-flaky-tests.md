---
id: 0109
title: Fix the four tests that flake under load
owner: claude-opus (coordinator t1b)
depends-on: none
branch: task/0109-flaky-tests
---

# 0109 Make the flaky tests deterministic

These four tests pass alone but fail intermittently when the mini is busy (two workers plus CI):
- `testPageIsUncoveredWhenNoScriptReturns`
- `Task0022OverlayDismissTests/testPageGesturesWhileChromeIsVisible`
- `AnnotationImporterTests.importProgress_reportsCorrectly`
- `BackgroundIndexingCoordinatorTests`, the whole class; find which cases flake

## Work
1. For each one, find the root cause: a fixed sleep or timeout, a race with the main queue or a Task,
   a shared singleton or global state between tests, or ordering of async progress callbacks.
   Reproduce it under load first, for example with `-test-iterations 20 -run-tests-until-failure`
   while a CPU hog runs in parallel (`yes > /dev/null` ×4, killed afterwards).
2. Fix each test or the code under test so it is deterministic. Wait on real conditions with
   expectations or predicates, not on wall-clock sleeps. Inject clocks and queues where needed.
   Don't just raise timeouts unless the timeout guards a genuine upper bound, and explain any you raise.
   If the flake comes from a real product race, fix the product code and say so in the report.
3. Don't add retries to CI as the fix.

## Tests / gates
- Each of the four passes 20 iterations under the CPU hog (paste the summary lines in the report).
- Full unit plus UI suite green.
- Report: the root cause per test, in one or two lines each.
