---
id: 0022
title: While the reader overlay is showing, a tap anywhere outside it hides it
owner: codex
depends-on: none
spec: none
branch: task/0022-overlay-dismiss
---

# 0022 — Overlay dismiss hit area

Owner feedback (Eli, 2026-12-06, on the phone): when the book settings
overlay (reader chrome: toolbars / settings panel) is showing, he frequently
taps to hide it and the page turns instead.

## Wanted

1. While the overlay is visible, a tap anywhere on the page that isn't on an
   overlay control hides the overlay and **never turns the page**, including
   the left/right edge tap zones.
2. A swipe while the overlay is visible also doesn't turn the page; it just
   dismisses (or is ignored, whichever is simpler and feels natural).
3. Once hidden, tap zones behave as before (edge taps turn, centre tap shows).
4. Links in the text don't fire while the overlay is visible: the tap just
   dismisses.

## Done when

- Unit/UI test: overlay visible + edge tap → overlay hidden, page index
  unchanged; overlay hidden + edge tap → page turns.
- Full default test plan green.
