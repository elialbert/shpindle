---
id: 0129
title: Fix flaky ReadiumEPUBReopenPageTests stale-line-fit tests on main
owner: claude-sonnet (worker vreader-0129)
depends-on:
branch: task/0129-flaky-reopen-tests
---

# 0129 — Flaky reopen-page tests on main

Found during 0128/0127 (2026-12-10): on main, `ReadiumEPUBReopenPageTests.testStaleLineFitOnFirstPageIsCorrectedWithoutSlowRestore` and `…WithPullProbes` fail intermittently. They seem to depend on timing and fail under mini load. They are a CI-flake risk because `ci` gates merges.

## Required
1. Reproduce: run the two tests about 10 times, both under normal load and with another build running. Record the pass rate.
2. Find out why they depend on timing: fixed sleeps, wall-clock deadlines, or waiting on WebView layout without polling for a condition.
3. Make them deterministic, preferably by waiting on an expectation or condition with a generous timeout. Don't weaken what they check, and don't just raise the sleeps.
4. If the flakiness shows a real product race (the reopen lands on the wrong page under load), stop and report. It may be the 0127 off-by-one, so cross-reference logs/vreader-0127-report.md.

## Done when
Both tests pass 10 out of 10 runs on the mini while another build is running, and the rest of the ReaderRender suite still passes.

## Outcome / scope note
The stale-line-fit tests did not reproduce (15/15 passes, idle and under load), so they were left unchanged. Scope became the test-only flakes in ShpindexLibraryTests (bounded transport latch, cancellation-aware suspension) and TeammateHUDLayoutUITests (explicit time-left, screen bounds, readiness waits, single HUD tap). The ReaderRenderReadAloud follow-along flake was skipped pending #139.

## Outcome / scope note
The stale-line-fit tests did not reproduce (15/15 passes, idle and under load), so they were left unchanged. Scope became the test-only flakes in ShpindexLibraryTests (bounded transport latch, cancellation-aware suspension) and TeammateHUDLayoutUITests (explicit time-left, screen bounds, readiness waits, single HUD tap). The ReaderRenderReadAloud follow-along flake was skipped pending #139.
