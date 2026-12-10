---
id: 0070
title: Release probe hygiene + perf/settings follow-ups
owner: Claude Sonnet (coordinator t1b)
depends-on: 0061, 0069
branch: task/0070-perf-probe-hygiene
---

# 0070 Release probe hygiene + perf/settings follow-ups

Type: bug fix / hygiene (no user-visible behaviour change except fewer wasted JS calls)

## Why
Follow-ups from PR #65 (0061 profiling) and #73 (0065) reviews, plus the 2026-12-09 phone perf log:
Release `probeWebFrame` polls every 150 ms for up to 12 s on every scene `.active` and prefs change,
times out at ~12.2 s while backgrounded, and can queue up to ~80 JS calls when the WebView isn't painting.

## Scope
1. `probeWebFrame`: make it single-flight (one in-flight probe per reader; a new trigger supersedes or
   coalesces with the pending one; 0069 already added a probe id cleared on attach/detach — build on it).
   Do not poll while the scene is not `.active`; cancel the pending probe on background. Keep Release
   behaviour otherwise; with the 0069 bridge on, prefer the pushed signal where it already exists.
2. `PageTurnTrace.observeTouches` gesture recognizer: DEBUG-only (or justify in the report why Release needs it).
3. Unit tests for the `ReaderPerformance` ring: wrap/order, first-finish-wins, export has no identifying keys.
4. #73 P2s: vertical `SettingsSliderRow` variant value text gets `fixedSize` like the horizontal one; UI test
   asserts the value text, and waits on `title` (`waitForExistence`) instead of `exists`.

## Out of scope
Readium fork/sleeps, slider gesture changes (#71), bridge release enablement.

## Gates
- Fast plan green; new unit tests green; 0061 ReadingPerformanceTests green via scripts/perf-run.sh.
- Report: before/after count of probe JS calls for (a) foreground with a painting WebView, (b) a 15 s background.
