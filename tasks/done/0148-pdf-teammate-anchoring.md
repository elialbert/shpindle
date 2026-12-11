---
id: 0148
title: PDF teammate highlight anchoring and real-HTML test
owner: claude-sonnet (worker vreader-0148)
depends-on:
branch: task/0148-pdf-teammate-anchoring
---

## Goal
A teammate's highlight should show on the same words in a PDF and an EPUB even when the quote spans a line break or inline markup. Today these quietly fail to draw, so a teammate highlight is missing for no visible reason.

## Scope
1. **PDF anchoring is exact-substring only.** `PDFTeammateAnnotationRenderer.lineRects(for:on:text:)` (vreader/Views/Reader/PDFTeammateAnnotationRenderer.swift:118) does `text.range(of: needle, options: .caseInsensitive)` on `page.string`, with the needle trimmed to 160 chars. A quote that crosses a line break (newline or hyphenation in `page.string`), has curly vs straight quotes, NBSP or doubled spaces then returns no rects (NOTES 0099 follow-up; verified). Reuse the normalisation the EPUB side already has (`TeammateQuoteText` in vreader/Services/Reader/ReadiumDecorationHighlightAdapter+Teammates.swift, with its `origins` map from normalised offset back to original) to match against a normalised copy of the page text and map the match back to an NSRange for `page.selection(for:)`. Fall back to `PDFDocument.findString` on the page only if the normalised match fails. Keep the 160-char cap behaviour (match a prefix) so long quotes still anchor.
2. **Real-HTML EPUB test.** The teammate-quote tests only cover plain strings; add a ReaderRender (real navigator) or fixture-based test where a teammate quote spans inline elements (`<em>`, `<span>`) in the fixture EPUB and still gets its decoration parts (NOTES #131/0123 follow-up). If the existing fixture lacks inline markup, add one small chapter to a test fixture, not to shipped resources.

## Out of scope
- Own-vs-teammate stacking order, passive-overlap tap target width, presence cadence.
- Annotation sync protocol; the teammate presence poll.

## Acceptance
- Unit tests in vreaderTests/Views/Reader/PDFTeammateAnnotationRendererTests.swift: a quote with a line break, curly quotes, and double spaces each locate rects on a generated PDF page; a missing quote still returns no rects and no crash.
- The real-HTML test from scope 2 passes alone and in the full plan.
- Fast plan green via `guirun buildq`. No busy loops or synthetic CPU stress.

## Model: claude-sonnet
