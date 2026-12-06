---
id: 0013
title: Progress slider labels show read and remaining
owner: codex
depends-on: 0002 (merged)
branch: task/0013-slider-read-remaining
---

# 0013 — Progress slider labels show read and remaining

## Problem

Owner, 2026-12-06: the labels left and right of the progress slider show the
same number. In `vreader/Views/Reader/ReadiumEPUBHost+BottomChrome.swift`
(~line 87–93) the leading label is `chromeChapterTitle ?? percentage` and the
trailing label is `percentage`, so without a chapter title both read e.g. "45%".

## Wanted

- Leading (left) label: how much has been read, e.g. "45%".
- Trailing (right) label: how much remains, e.g. "55% left". The existing
  tap-to-toggle time readout (`ReaderBottomChrome`, persisted `.time` mode)
  stays: in time mode the trailing label shows the time as today; in the
  default mode it shows the remaining percentage. Only the Readium host's
  default-mode text changes.
- While dragging / while a seek is pending, the leading label must not be
  blanked and the trailing label must not be overridden by the preview: both
  show the previewed read/remaining percentages (in default mode).
- Both update live while dragging (the 0002 preview) and follow the
  navigator-reported progression after release, as now.
- Round so the two always add up to 100 (compute remaining from the rounded
  read value).
- The chapter title, if currently shown in the leading slot, no longer
  displaces the read percentage. Keep it visible elsewhere only if there is
  an obvious existing place; otherwise drop it from the slider row and say so
  in the report (small call, owner may flip).
- Accessibility labels say "45 percent read" / "55 percent remaining".
- Readium EPUB path only; leave other formats' chrome alone.

## Done when

- Unit test for the label formatting (0%, 0.4%, 45.5%, 99.6%, 100%).
- Tests (or a documented manual check with screenshots) showing both labels
  visible and complementary at rest, mid-drag/pending seek, and after the
  jump settles on the navigator-reported progression; and that time mode
  still shows the time.
- The app builds.
