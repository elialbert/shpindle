---
id: 0163
title: Make the test plans fast — parallel simulators, less serial work
owner: claude (worker vreader-0163)
depends-on: 0161 (ReaderRender runtime; land it first or rebase on it)
branch: task/0163-parallel-tests
---

## Goal
Eli 2026-12-11: review-fix rounds take 20-45 min, and "it's definitely the tests". "Figure out if we
can do the tests in parallel or otherwise speed them up. Both the desktop and the mac mini have
beefy many-core processors."

Today every worker brief and the deploy gate run with `PARALLEL=0` (one simulator, serial XCTest),
and `buildq` caps concurrent builds on the mini. The Fast plan is about 4,150 tests; ReaderRender
took 880 s on 2026-12-11; 3 workers + deploys share the mini.

## Do (investigate, measure, then change what wins)
1. Baseline on the mini: wall-clock for build-for-testing, Fast, ReaderRender and UI plans, and
   per-test-class durations (from the xcresult). Note the mini's core count and RAM.
2. Find out why PARALLEL=0 became the rule (git log/blame on scripts/run-tests.sh and AGENTS.md:
   flaky shared state? sim boot cost? memory?). Fix the cause rather than keep serial if feasible.
3. Try XCTest parallel testing (`-parallel-testing-enabled YES`, `-parallel-testing-worker-count N`
   on simulator clones) for Fast and ReaderRender. Find the best N for the mini, given up to 3
   workers sharing it. Make tests that share files/defaults/singletons safe to run in parallel,
   or mark those classes serial.
4. Build once, test many: confirm the build-for-testing incremental fast path works in worker
   worktrees (each has its own .derived: cold builds?). Consider a shared module cache.
5. Revisit `buildq`'s concurrency limit (factory side: report the number you'd pick; the
   coordinator changes buildq).
6. The desktop (Linux, many cores) cannot run iOS sims. Report whether any meaningful slice
   (pure-Swift model/parsing logic) could run there via a SwiftPM target on Linux. Report only;
   don't restructure the project for it in this task.
7. Update run-tests.sh defaults, AGENTS.md and the task's report with the new recommended
   invocation for workers (fix rounds: targeted + Fast) and for the deploy gate.

## Acceptance
- [ ] Before/after table: Fast, ReaderRender, UI wall-clock on the mini (same load conditions).
- [ ] Fast plan at least 2x faster, or a measured explanation of why not.
- [ ] No new flakes: Fast run 3x in parallel mode, all green (list any test you had to serialise).
- [ ] Recommendations for buildq limit and the desktop/Linux idea in the report.
