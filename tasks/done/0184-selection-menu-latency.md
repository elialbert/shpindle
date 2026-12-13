---
id: 0184
title: Make the text-selection menu appear faster
owner: claude (worker vreader-0184)
depends-on: 0173
branch: task/0184-selection-menu-latency
---

# 0184 — selection menu latency

Eli's phone diagnostics (Copy Logs, 2026-12-12) show the menu that appears
after selecting text (Highlight / Note / Copy …) takes about a second:
`touchDownToRequest=579` ms (finger down → app asks for the menu) and
`requestToShown=458` ms (ask → menu on screen). Eli: "sure" to a task.

## Do

1. Reproduce and measure on the iPhone 17 Pro sim with the existing
   diagnostics timing (same two numbers), EPUB and PDF, short and long
   selections. Record a baseline table.
2. Find where each half goes: long-press recognizer delay / selection-change
   debounce / waiting for JS selection rect before requesting; and on the
   show side — building the menu (teammate-overlap lookups, highlight queries,
   colour swatches), main-thread work, animations.
3. Fix the avoidable parts (e.g. request the menu as soon as the selection
   settles, precompute or cache what the menu needs, move queries off main).
   Don't change system long-press timing users rely on to start selection.
4. Target: total under ~400 ms on the sim; report before/after numbers.

## Acceptance

- Tests for any logic changed (debounce, caching); existing selection/menu
  ReaderIntegration tests stay green.
- Fast suite + deploy gate green; perf numbers before/after in the report.
- Phone check steps for Eli (select text, menu should feel immediate; Copy
  Logs shows the two timings).
