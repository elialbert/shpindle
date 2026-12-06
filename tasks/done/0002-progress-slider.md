---
id: 0002
title: Progress slider: live readout while dragging, jump on release
owner: codex (coordinator t1b)
depends-on: PR #2 (fork setup)
branch: task/0002-progress-slider
---

# 0002 — Progress slider: live readout while dragging, jump on release

Reported by the owner on an iPhone (2026-12-05), paged EPUB on Readium.

## Problem

Dragging the reader's progress slider and releasing does nothing: the
reading position doesn't change. Either the thumb snaps back, or it moves
while the label underneath keeps showing the old value. The label also
doesn't follow the drag, so you can't aim for a target such as 56%. In the
simulator the label showed the same percentage at both ends of the slider.

## Wanted

1. While dragging, a live readout of the target: the percentage, ideally
   with the chapter title (or page) at that point.
2. On release, navigate to that position (Readium `locate(progression:)` or
   the equivalent) and update the label.
3. The label always matches the current reading position after a page turn.

## Done when

A regression test covers the slider-to-position mapping and the
label update. In the simulator, dragging to about 56% and releasing lands near
56% and the label agrees. Screenshots of the drag readout and the result are
in the report.
