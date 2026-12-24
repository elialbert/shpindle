---
id: 0250
title: Ignore tap-to-turn taps that land while the app is not active
owner: claude (worker vreader-0250) (coordinator t1b)
depends-on: []
branch: task/0250-no-turn-while-inactive
---

# 0250 No tap-to-turn while the app is inactive

## Why
Eli (2026-12-23): "recent open was a page behind- me or bug?" PositionTrace (4.0.20+, build 2123) shows:
- 21:13:28Z `snap ev=foreground` at pos 356 ("the metaphorical oubliette…").
- 21:15:24.441Z `turn src=tap-prev x=0.035 y=0.749 … app=inactive` (356 → 355). Its perf line: `tapBackward inputToHandler=202ms` (normal is 15-40 ms).
- 21:15:24.675Z `snap ev=background` saved 355; later opens correctly restored 355.

So a real touch at the far left edge (x=0.035, ≈14 pt, just outside 0244's 10 pt dead zone) was delivered after the scene had resigned active, as Eli was leaving the app (lock, home swipe, or a system panel). The reader turned the page, and the background snap then saved and synced the wrong place. Eli: "yep!" to ignoring these.

## Do
1. In the tap-to-turn router (EPUB and PDF, `ReaderTapZoneRouter` and its callers), swallow a tap when the app/scene is not `.active` at the moment the turn would fire. Swallowed means no page turn and no chrome toggle. Read the state in one place (a small injectable check so tests can drive it).
2. Taps only. Don't change swipes, keyboard/remote/VoiceOver page turns, read-aloud follow or programmatic moves (0249 covers untraced moves on inactive).
3. Telemetry: log each swallowed tap as PositionTrace `tap-ignored reason=inactive x=<0..1> y=<0..1>`, the same form 0244 uses for `edge=`, with no turn line.
4. Leave 0244's 10 pt edge constant as it is (owner-may-flip; this tap was at about 14 pt and is handled by step 1).

## Done when
- Unit tests: router with state active → turns; inactive/background → no turn, no chrome toggle, `tap-ignored reason=inactive` logged; edge-zone behaviour unchanged.
- Runtime check on the sim (UI test or a driven run): a tap delivered while inactive doesn't turn, and normal taps still turn after returning to active.
- Fast plan passes.
