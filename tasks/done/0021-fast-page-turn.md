---
id: 0021
title: One page-turn style: a very fast directional slide (remove the setting)
owner: claude (coordinator t1b)
depends-on: none (0003 merged)
spec: none
branch: task/0021-fast-page-turn
---

# 0021 — Fast page-turn animation

Owner feedback (Eli, 2026-12-06, on the phone): page turns are fast now but
have no animation, so it isn't obvious which way the page turned. "We still
need a very fast animation so it's obvious which way the page turned."
Task 0003 made turns instant by default, with a **Page turn: Instant / Quick
slide** setting.

## Wanted

Owner decision: there is only one right way, a very fast animation. No option.

1. **Every page turn is a very fast directional slide** (aim for ~120–150 ms,
   ease-out). Forward slides left, back slides right.
2. **Remove the Page turn setting** (Instant / Quick slide) entirely: the UI
   row, the preference, its storage key (ignore/clean up any saved value) and
   the instant code path, with their tests.
3. **Never slows reading:** the new page content is ready at the start of the
   animation, and a tap or swipe during an animation finishes it immediately
   and starts the next turn (rapid tapping must not queue up or lag). Swipes
   follow the finger and finish at the same fast speed.
4. Respect iOS Reduce Motion: use a quick cross-fade instead of a slide.

## Done when

- The setting and its tests are gone; no dead code left behind.
- In the simulator: measured animation duration in the report, rapid
  tapping (e.g. 5 taps in 1 s) turns 5 pages with no lag or dropped taps.
- Full default test plan green.
