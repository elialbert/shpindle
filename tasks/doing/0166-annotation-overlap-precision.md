---
id: 0166
title: Teammate annotations precision (0164 leftovers): tap-position overlaps, badge-first PDF taps, spine order
owner: claude (worker vreader-0166)
depends-on: none
branch: task/0166-annotation-overlap-precision
---

Follow-up to #170 (0164). Codex round-2 P2s deferred under the 2026-12-11 round cap; details in
`logs/vreader-pr170-review2.md` and `logs/vreader-pr170-disposition.md` (coordinator side; the brief
carries the text). Eli: "when highlights overlap, we should show all overlapped notes and annotations
and who they're from."

## Do
1. EPUB overlap membership by tap position: use Readium's rendered ranges (hit-test the tap point
   against each decoration's client rects in the JS layer) instead of chapter-wide quote-text matching.
   No false overlaps from repeated text or unshared parts; overlaps under 4 characters count.
2. PDF: a tap on a teammate badge opens that teammate's card even when the badge sits over fully
   shared text. Resolve badge hits before the own-highlight tolerance fallback in `PDFViewBridge`.
3. Highlights list order when total progression is missing: real spine order plus local position
   (from the publication's reading order), not a 5%-per-chapter guess or basename grouping.

## Acceptance
- [ ] Unit tests for 2 and 3 through the production path; for 1, a UI test on an EPUB fixture where the
      same sentence appears twice and only one copy is shared, plus a short (≤3 char) overlap.
- [ ] The existing full-cover UI test (`ReaderRenderTeammateQuoteTests`) still passes.
- [ ] Fast green; ReaderRender green (PARALLEL=1 WORKERS=3).
