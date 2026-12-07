---
id: 0046
title: Tap an image to open a zoomable viewer
owner: codex (coordinator t1b)
depends-on: —
branch: task/0046-image-viewer
---

# 0046 — Image viewer (Eli 2026-12-07)

"clicking on an image should open a zoomable image viewer with an x out"

## Wanted
- Tapping an image in an EPUB opens a full-screen viewer: pinch and
  double-tap zoom, pan, an X close button (swipe-down to dismiss if cheap).
- Must not break tap-to-toggle-HUD on text, link taps, text selection or ink.

## Done when
- Build passes and Fast is green. Unit/UI test with a fixture EPUB that has an
  image; screenshot of the viewer.
