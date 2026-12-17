---
id: 0229
title: Teammate initial badges sit in the margin, not on the text
owner: claude-sonnet (coordinator t1b)
depends-on: []
branch: task/0229-badges-in-margin
---

# 0229 Teammate initial badges sit in the margin, not on the text

## Why (Eli, 2026-12-17, two phone screenshots, dark theme EPUB)
"would there be a way to put any initials like this outside the margins
instead of on top of text?" … "related issue: see if you can improve both".
Eli's own request, so OK despite maintenance mode.
1. A teammate highlight that starts mid-line draws its initial badge over the
   line ABOVE (between words), covering text.
2. A highlight that starts on a page's first line draws its badge above the
   line, clipped by the top of the page (only the lower half visible).

Cause: `ReadiumTeammateBadge.template` (Shpindle/Services/Reader/
ReadiumDecorationHighlightAdapter+Teammates.swift) uses `layout: .bounds`
with the default width, so the badge is placed at the highlight's first
glyph with `left:-3px; top:-9px`.

## Approach (suggested; confirm in code)
- Readium's `HTMLDecorationTemplate.Width.page` (decorator.js
  `style.width === "page"`) sizes the box to the page column and snaps its
  left to the page edge. Put the badge in such a template, vertically
  centred on the highlight's FIRST line (not above it), horizontally in the
  left page margin. Reply badges / slot offsets (task 0164, 0227) stack
  inside the margin (or, if the margin can't fit them, collapse to a "+N"
  or stack vertically; owner-may-flip, say what you chose).
- Margin too narrow for a 14px badge (smallest page-margin setting): fall
  back to a position that covers no text and isn't clipped (e.g. just inside
  the line's left edge but never above the page top). State the threshold.
- Scroll mode and two-column/landscape spreads: badge goes in the margin of
  the column the highlight is in.
- Tapping the badge still opens the thread (only the badge is activable;
  ReadiumTeammateClickable).
- PDF (PDFTeammateAnnotationRenderer.swift `makeBadge`/`drawReplyBadges`):
  same rule — badge in the page's left margin beside the first line,
  clamped inside the page bounds (never clipped at the top).

## Done when
- EPUB and PDF badges never overlap the book's text and are never clipped
  by the page top, in paged, scroll, and spread modes.
- Existing badge tests (ReaderRenderRecorder task 0164 "badge is top-most at
  its centre", 0227 reply badges) still pass; add a test that the badge
  rect is left of the text column and inside the viewport for a highlight
  on a page's first line and for one starting mid-line.
- Screenshots (simulator, dark theme): mid-line highlight, first-line
  highlight, two teammates on shared text, a PDF page.
