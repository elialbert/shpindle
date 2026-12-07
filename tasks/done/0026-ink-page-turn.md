---
id: 0026
title: Ink and annotation overlays move with the page turn
owner: claude
depends-on: 0023 (ink drawing), 0024 (ink sync)
branch: task/0026-ink-page-turn
---

# 0026 — Ink and annotation overlays move with the page turn

## Problem (Eli, on the phone, 2026-12-06)

Ink drawn on a page looks great, but on a page turn:
- leaving a page with ink: the ink stays on screen for an instant after the
  page has moved away;
- arriving at a page with ink: the ink pops in after the page has settled.

This applies to every overlay-style annotation (ink, notes/markers, anything
drawn above the page). Regular highlights already animate correctly with the
page, presumably because Readium renders them inside the page's web content.

## Wanted

Annotations are part of the page during a turn: they slide/curl with the page
content in both directions, with no lingering frame and no pop-in. Swipe
gestures that are dragged partway and cancelled must keep the ink on the
original page.

Likely approaches (worker's call, explain in the report): render ink inside
the page (e.g. Readium decoration / injected SVG or canvas in the page's web
view, as highlights do), or attach the overlay to the paginated view's
per-page container so it is transformed with it, pre-rendering the next and
previous pages' ink. Don't just hide during the transition and fade in after.

## Done when

- Turning to and from a page with ink shows the ink moving with the page,
  both swipe and tap turns, both directions, in a 60 fps simulator capture
  (before/after described in the report, as 0011 did).
- A partial swipe that is cancelled leaves the ink in place.
- Drawing, erasing, ink sync and highlight behaviour are unchanged.
- Tests cover the new rendering path where it's testable; lint and the
  relevant test files pass.
