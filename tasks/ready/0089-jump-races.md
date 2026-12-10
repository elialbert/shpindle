---
id: 0089
title: Slider/link jump races (superseded jump ends newer hold; link tap during jump dropped)
owner: claude-opus (coordinator t1b)
depends-on: none
branch: task/0089-jump-races
---

# 0089 Bug: overlapping navigation jumps

Review follow-ups on the bottom-chrome slider and link history.

## Work
1. Slider: when a scrub jump is superseded by a newer one, the older jump's late completion
   callback can end the newer jump's position hold, so the bar/label snaps back or the reader
   lands on a stale position. Tag each jump (generation token) and ignore completions that are
   not the latest.
2. Slider drag ticks appear to re-render the reader body on every tick (possible stutter).
   Confirm with a test or log; if true, keep per-tick updates to the chrome only.
3. Link history: a link tap during an in-flight jump is dropped; the origin is read after the
   async locate (can record the wrong origin during a page-turn); `move` can push a no-op Back
   entry; history pills flicker disabled during jumps. Fix what is cheap and safe; list the rest
   in the report.

## Tests
Unit tests for: superseded-jump completion does not end the newer hold; link tap during an
in-flight jump is honoured (or queued); no-op move does not push a Back entry; origin captured
before the async locate.
