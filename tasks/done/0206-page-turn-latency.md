---
id: "0206"
title: Profile and cut page-turn latency (tap ~200 ms, swipe ~400 ms)
owner: claude worker vreader-0206 (mini)
depends-on:
branch: task/0206-page-turn-latency
difficulty: Opus (perf, rendering/timing, cross-module)
---
# 0206: profile a full page turn and cut where the time goes

## Why
Eli (2026-12-13) is "very motivated by performance". 0202 (#206) measured the
content-anchor JS at <1% of a turn, but whole turns are slow: tap ~200 ms,
swipe ~400 ms, chapter tap ~225 ms (sim, mini). Eli: "sure" to profiling and
cutting it.

## Do
1. Break a turn into phases (input → Readium navigator → WKWebView scroll/paginate →
   paint → location callback → our save/anchor/HUD work) with signposts and the
   existing ReaderPerformance probe (`ReaderPerformance.lastTurn`, 0202). Report
   median/p90 per phase for tap, swipe, chapter tap, before and after.
2. Find the biggest phases and cut them: animation durations/settle waits,
   redundant JS evaluations, main-thread work on the turn path, layout passes,
   anything waiting on a timer. Prefer removing waits over adding caches.
3. Swipe ~2x tap: check whether it is gesture/animation time (feel) or real work.
   Don't shorten an animation in a way that looks worse on the phone — say so and
   leave it as an owner-may-flip default.
4. Keep the newest-wins location gate and position correctness intact; tests stay green.
5. If device numbers differ from sim, note it; phone numbers can come via the
   diagnostics perf upload if enabled.

## Done when
- Per-phase table before/after in the report; measurable median cut on tap and swipe,
  or a clear explanation of why the remainder is irreducible (Readium/WebKit).
- No visible regression (turn animation, HUD, selection) and no position change.
