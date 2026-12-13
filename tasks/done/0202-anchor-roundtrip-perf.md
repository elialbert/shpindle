---
id: 0202
title: Measure (and if worthwhile remove) the per-location content-anchor JS round trip
owner: claude (worker vreader-0202)
branch: task/0202-anchor-roundtrip-perf
depends-on: 0181
difficulty: Sonnet (instrumentation; escalate to Opus if the script change is needed)
---

# 0202 — Measure the per-location anchor round trip

## Why
0181 audit follow-up F7 (logs/vreader-0181-report.md). Since 0173 every reported location awaits one `evaluateJavaScript` (`currentContentAnchor`) before the app hears it. perf-run's "Readium navigation" phase is 8-17 ms per turn but doesn't separate this call, so its share of turn latency is unknown.

## Do
- Add a DEBUG perf mark around the call in `EPUBNavigatorViewController.computeCurrentLocationAndViewport` (feed `ReaderPerformance` marks / perf-run output).
- Run `scripts/perf-run.sh` and report the call's median/p90 per tap/swipe/chapter turn.
- If it is a measurable share (say ≥ 3 ms median or ≥ 15% of the phase), capture the anchor in the page script's `progressionChanged` message instead of a second round trip, keeping 0181's newest-wins location gate correct. Otherwise stop after measuring and report.

## Acceptance
- [ ] Numbers in the report; perf-run no regression.
- [ ] If changed: ReaderIntegration (incl. `ReadiumLocationOrderTests`) + ReaderRender green.
