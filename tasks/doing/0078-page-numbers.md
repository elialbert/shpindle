---
id: 0078
title: Page numbers in the scrubber + Go to page
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: none
branch: task/0078-page-numbers
---

# 0078 — Page numbers in the scrubber + Go to page

Owner: (claim)  ·  Repo: shpindle (vreader)  ·  Requested by Eli 2026-12-09

## Goal
1. While scrubbing (ReaderScrubber / ReadiumEPUBHost+BottomChrome, plus the PDF and TXT
   equivalents), the scrub preview shows the page number the thumb points at
   ("Page 123 of 456"), updating live with the thumb. The resting bottom chrome shows the
   current page too if it fits without clutter.
2. A "Go to page…" action: Eli wants it "somewhere". Default: an entry in the reader's
   TOC/contents sheet (TOCSheet) AND tapping the page label in the scrubber. It opens a
   numeric field (1…N), validates, jumps, and closes. An invalid number shows an inline error, no jump.

## What "page" means (coordinator default, owner-may-flip)
- **PDF:** real page index (1-based).
- **EPUB:** if the publication has a `page-list` (print page numbers), use those labels
  (they may be non-numeric, e.g. "xii"; Go to page matches by label). Otherwise use
  **Readium positions** (`positionsByReadingOrder` / `positions`, ~1024-char chunks):
  stable across devices/fonts, so a page number means the same place on both phones.
  Do NOT use rendered screen pages (they change with font/size/orientation).
- **TXT:** use whatever the existing TXT engine exposes as stable positions; if nothing
  sensible exists, show percent only and skip Go to page for TXT (state it in the report).
- Positions are computed by Readium and may be slow for big books: compute off the
  main thread and cache per book. The open path must not get slower (0058/0077 instant
  open work; check with scripts/perf-run.sh, before vs after numbers in the report). Until positions
  are ready, the scrubber falls back to the current percent display.

## Accessibility
VoiceOver: the scrubber value reads "Page X of Y". The Go to page field has a label, and
the jump posts a screen-changed announcement.

## Tests
- Unit: page lookup (progression→page, page→locator) for page-list and positions
  cases, out-of-range input, PDF.
- UI: open the seeded EPUB, use Go to page from the contents sheet, and assert the scrubber
  label shows that page.

## Out of scope
Changing ink anchoring; sync-protocol changes (page numbers are display only).
