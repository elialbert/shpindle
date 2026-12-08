---
id: 0057
title: Page-turn hot path - make turns as lag-free as possible
owner: claude-sonnet (coordinator t1b)
depends-on: 0056 (restore/rotation rework, PR #59) should merge first
branch: task/0057-page-turn-hot-path
---

# 0057: page-turn hot path

Eli (2026-12-08): "investigate the hot path for page turns and get it as lag free as possible".

## Investigate
- Trace everything that runs on a page turn, from the tap or swipe to the settled page:
  - gesture recognisers (0049 tap observer);
  - Readium `goForward`/`goBackward`;
  - location delivery and position saves (DB writes, sync enqueue);
  - ink layer measure and redraw;
  - decoration and highlight application;
  - line fit (0053);
  - restore checks (0056);
  - the ReaderRender recorder (DEBUG only);
  - the HUD and footer page-number updates;
  - any JS evaluated per turn.
- Measure it. Use signposts (`os_signpost`) or the existing recorder for the latency from input to settled page and
  the main-thread work per turn. Take numbers on the simulator, and list what should be confirmed on a device.
- Look for main-thread blocking: synchronous SwiftData/DB saves, JSON encoding, `evaluateJavaScript` round trips,
  layout passes, redundant decoration applies, and timers or debounces that delay the visible turn.

## Fix
- Remove or defer the work that doesn't need to happen before the page is visible: debounce saves, move them off
  the main thread, coalesce JS calls, skip no-op redraws.
- Keep correctness:
  - position persistence (0056 rules: never save an unreached position);
  - ink on the right page;
  - no highlight flash (0053);
  - the HUD tap behaviour (0049).

## Acceptance
- A before-and-after table of per-turn latency and main-thread time, with the method recorded so it can be rerun.
- A cheap regression guard if feasible: a perf test or a recorder assertion on turn latency, tolerant of a loaded Air.
- The Fast and ReaderRender plans green.
- The report lists anything that only a device run can confirm.
