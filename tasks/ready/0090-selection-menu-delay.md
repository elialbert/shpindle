---
id: 0090
title: Delay between selecting text and the edit menu appearing
owner: claude-opus (coordinator t1b)
depends-on: none
branch: task/0090-selection-menu-delay
---

# 0090 Perf bug: selection → edit menu is slow

Eli (phone, 2026-12-09): "a bit of slowdown when I highlight a word and then wait for the menu."
Not yet reproduced or measured.

## Work
1. Measure first: add timing logs (existing perf log style, visible in Copy Logs) from the
   selection change (Readium selection callback / JS selectionchange) to the edit menu being
   presented. Measure in the simulator on an EPUB and a PDF.
2. Find where the time goes. Suspects: work done synchronously on each selection change
   (highlight hit-testing, dictionary/Look Up availability checks, menu item building, JS
   round-trips for the selection rect, any re-render of the reader body or chrome).
3. Fix the cause: debounce, defer or cache that work so the menu appears at the system's
   normal speed. Don't remove menu items.

## Tests
A unit test for whatever is debounced/cached, plus the before/after timings in the report.
