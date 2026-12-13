---
id: 0183
title: Swipe to turn pages while the HUD is showing
owner: claude (worker vreader-0183)
depends-on: 0173
branch: task/0183-swipe-hud
---

# 0183 — page-turn swipes work with the HUD on

Eli (2026-12-12): "see if it can make sense for swipe to turn the page to
still work, with the hud on."

Today, with the reader HUD (top/bottom chrome) visible, horizontal swipes
don't turn the page. First decide whether it makes sense, then build it if so.

## Do

1. **Find out why swipes are blocked** with the HUD up (overlay eating
   touches? pagination gesture disabled while chrome is visible? a tap-to-
   dismiss layer?). Write it in the report.
2. **Feasibility call** in the report: conflicts with HUD controls (progress
   scrubber/slider, buttons, any horizontally scrolling HUD element), with
   text selection, and with vertical/scroll modes and PDFs. If it makes sense
   (expected: yes, for swipes that start on the page area, not on HUD
   controls), implement it; if not, stop and explain why with options.
3. **Behaviour (conservative default, owner-may-flip):** a swipe that starts
   on the page content turns the page and **keeps the HUD visible** (progress/
   page label update live); swipes starting on HUD controls behave as today;
   taps keep their current meaning (tap toggles HUD). Same for EPUB
   paginated and PDF; scroll mode unchanged.
4. No regressions to edge-tap turning, selection, link taps or the
   teammate-note/highlight menus.

## Acceptance

- Tests first: ReaderIntegration case that shows the HUD, swipes, and asserts
  the page advanced and HUD state; a case that a drag on the scrubber does not
  turn the page.
- Fast suite + deploy gate green.
- Report includes phone check steps for Eli.
