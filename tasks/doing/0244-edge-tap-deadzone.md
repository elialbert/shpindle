---
id: 0244
title: Ignore page-turn taps in a thin strip at the left and right screen edges (grip rejection)
owner: claude (coordinator t1b)
depends-on: []
branch: task/0244-edge-tap-deadzone
---

# 0244 Edge no-touch strip for tap-to-turn

## Why
Eli (2026-12-20) found himself two pages back. PositionTrace (0242) showed three `tap-prev`
turns 2-4 s apart at x=0.022, 0.000, 0.000 (y≈0.41-0.47), i.e. a gripping thumb/palm on the
very left edge; earlier a `tap-prev` at x=0.000 and a `tap-next` at x=0.971 undone 0.6 s later.
Eli: "yes let's try the tiny no touch zone".

## Do
1. In the tap-to-turn router (EPUB and PDF), ignore a tap whose touch point is within
   `edgeDeadZone` = 10 pt of the left or right screen edge (window coordinates; owner-may-flip
   constant, one place). Ignored means: no page turn and no chrome toggle; the tap is swallowed.
2. Only taps. Swipes/pans that start at the edge, text selection, selection-drag paging (0239),
   links, highlights and VoiceOver are unchanged. Landscape/iPad: same strip on the physical left
   and right of the window.
3. Log each swallowed tap via PositionTrace: `tap-ignored edge=<left|right> x=<0..1> y=<0..1>`
   (no turn line), so the zone can be tuned from telemetry.

## Done when
- Unit tests: x at 0, 9.9 and 10 pt and the mirrored right edge; swipe starting at the edge still
  turns. A UI test (or the existing tap-zone test) shows a tap at x=2pt does not turn and a tap at
  x=30pt does.
- Fast plan passes.
