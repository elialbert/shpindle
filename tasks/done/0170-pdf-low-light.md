---
id: 0170
title: PDF page dims in low light (darker at minimum brightness)
owner: claude-sonnet (worker vreader-0170)
depends-on: none
branch: task/0170-pdf-low-light
---

Eli 2026-12-12 decided that PDFs should follow the EPUB low-light behaviour from #165 (0157). Today an EPUB page,
its highlights and ink dim as the brightness slider nears 0, but a PDF page stays at full
brightness ("PDF page brightest at b0").

## Do
1. At low brightness, dim the rendered PDF page content using the same curve and thresholds as EPUB low light (reuse the existing
   low-light model and do not add a second curve). At brightness 1.0 nothing changes.
2. Highlights, ink and teammate marks on the PDF stay consistent with the page. They must not end up brighter
   than the dimmed page, and must not be dimmed twice.
3. Do it without re-rendering or moving the page, so the visible page and position stay put while
   the slider moves.
4. Check whether nested SVG/foreignObject images in EPUBs get dimmed twice in low light (0157 follow-up). Fix it if they do, with a test; if they don't, say so in the report.

## Acceptance
- [ ] Unit test of the dim amount for a PDF at b0 / b0.3 / b1.0 through the production path; red first.
- [ ] ReaderRender test or screenshots at b0 / b0.3 / b1.0 on a PDF fixture showing the page darker at b0,
      and showing that the page does not move or reload during a slider change.
- [ ] Fast green; ReaderRender green.
- [ ] Phone-check steps in the report.
