---
id: 0006b
title: Win back vertical page length with bars reserved
owner: codex (coordinator t1b)
depends-on: 0006 (PR #43, merged)
branch: task/0006b-longer-page
---

# 0006b — Longer vertical page

## Problem

After 0006 the reader reserves the bar areas so text never sits under them,
but the gap above the text with bars hidden is ~25% of the screen height
(status bar + reserved top row + Readium top margin). Eli: "i do like a
longer vertical page".

## Wanted (Eli 2026-12-07: "yeah try 1+2")

1. **Slimmer bars + smaller top margin:** reduce the reserved top/bottom bar
   heights to what the controls need, and shrink the extra Readium top margin.
2. **Link-history row as an overlay:** the back/forward link-history row is
   no longer part of the reserved area; show it as an overlay (over the
   margin, only when there is history) so it costs no page height.

Keep 0006's guarantees: bars never cover text; toggling bars does not
re-paginate or shift text; portrait and landscape.

## Done when

- `testChromeReservesMarginsWithoutMovingEPUBText` (and any new test) passes;
  the report gives the before/after text area height in portrait on an
  iPhone 17 sim (target: clearly more lines per page).
- Sim screenshots, bars shown and hidden, portrait and landscape (wait for the
  book to finish loading before capturing landscape).
