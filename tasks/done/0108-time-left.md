---
id: 0108
title: "Time left in book" readout (setting, off by default)
owner: claude-sonnet (worker vreader-0108)
depends-on: 0106
branch: task/0108-time-left
---

# 0108 — "Time left in book" readout

Requested by Sara: an estimate of the time left to the end of the book, and optionally to the end of the chapter. It updates live from how fast this reader has been reading recently.

## Wanted
1. **Estimate.** Estimate reading speed from the reader's own recent progress, in characters (or progression) per minute.
   - Use smoothing (for example an EWMA over page turns).
   - Ignore idle gaps: a page shown for longer than about 3 minutes, or with the app in the background, does not count.
   - Ignore jumps: TOC, links, the slider, search, and position-offer Go.
   - Ignore backward moves and very fast skims (for example under 2 s a page).
   - Persist the speed per book, plus a global default, so a fresh book starts from the reader's usual speed.
   - Until there is enough data, show nothing. Do not show a made-up number.
2. **Display.** Show it at the bottom of the reader, next to the percent, in the same style: for example "2 h 10 min left in book", or the compact "2h 10m left".
   - EPUB is required. PDF too if it is cheap, using pages; otherwise hide it for PDF and say so in the report.
   - Optionally, chapter time left: a second setting, or a tap that toggles between book and chapter. Choose the simpler of the two.
3. **Setting.** Add a reader setting "Show time left", **off by default**. When it is off, nothing is computed or shown.

## Constraints
- Do not change pagination, layout metrics or page-turn timing. The readout must not cause the reader body to re-render on every tick. Update it only on page change, or at most once every 30 s.
- Do not touch the Shpindex sync code. The preference stays device-local (preferences sync comes later).

## Gates
- The Fast test plan passes (re-run it after any rebase). `--plan ReaderRender` passes.
- Unit tests for the estimator:
  - steady reading;
  - an idle gap ignored;
  - a jump ignored;
  - backward moves and skims ignored;
  - the cold start shows nothing until there is enough data;
  - the per-book speed is persisted and the global default is used for a new book.
- A UI test: the setting is off by default and nothing shows; turn it on, turn some pages, and the label appears.
- Simulator screenshots of the bottom bar with the readout, in light (`-readerTheme paper`) and dark (`-readerTheme dark`).

## Report
Include the changes, the heuristic and its constants, the tests run, and phone-check steps for Eli and Sara.
