---
id: 0131
title: Reader HUD facelift — no text/toolbar overlap; teammate marker gets an exact-position tick
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0131-hud-facelift
---

# 0131 — HUD facelift for the shared progress marker

Eli, 2026-12-10, on the phone (dark mode; the HUD on a 1057-page book): "sharing progress marker — working great, ui needs a facelift … the text and buttons are overlapping. have the hud take more space. … if the initial has a little vertical line showing exactly, so its easier to parse for big books like this."

## Observed (from his photo)
- The bottom HUD stacks the scrubber bar, a status row, and the toolbar (Contents, Notes, Draw, Display).
- The status row is "Page 412 of 1057 · 2: you, continued" on the left and "11h 2m left   61% left" on the right. It is drawn **on top of the toolbar icons**: Contents crosses "412" and "you,", the Notes pencil touches "continued", and the AA Display icon touches "61% left".
- The teammate marker is a blue circle with a white border and an initial ("S"). It sits above the bar, about 10px left of the orange thumb, and overlaps the last line of book text above the HUD divider.
- With 1057 pages, the circle alone doesn't show the exact spot.

## Required
1. **Layout:** the HUD takes more vertical space, so the scrubber, the status row and the toolbar each get their own row with real padding. Nothing overlaps at any Dynamic Type size up to at least XL, or on small phones (SE width). Long chapter labels truncate with an ellipsis and don't collide with the right-hand labels.
2. **Marker tick:** each teammate marker gets a thin vertical line (about 1–1.5pt, same colour as the marker) from the circle down to and across the bar, at the teammate's exact position. The circle may sit above it. The marker must not cover book text: it lives entirely inside the HUD area.
3. Several markers close together stay readable: ticks always show; circles may overlap or offset, but every tick shows its exact position.
4. Light and dark mode both look right. VoiceOver labels are unchanged or improved.

## Tests
- Snapshot or layout tests, if the project has them; otherwise a unit test that the marker x position equals the bar fraction × width, within 1pt.
- Simulator screenshots (dark, light, SE, large type) attached to the PR description or the report. The coordinator checks them through a subagent.

## Phone check
Open a long book where a teammate has progress: there's no overlap in the HUD, and the tick points exactly at the teammate's spot on the bar.
