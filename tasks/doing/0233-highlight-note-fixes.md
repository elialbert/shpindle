---
id: 0233
title: Highlight and note fixes (PDF page, lost notes, export, colours)
owner: claude-sonnet (coordinator t1b)
depends-on: []
branch: task/0233-highlight-note-fixes
---

# 0233 Highlight and note fixes (PDF page, lost notes, export, colours)

## Why (Eli, 2026-12-18: "do a long pass over the shpindle ios app codebase. there are some bugs hiding, find and fix them. take a look for UI wonkiness and fix that as well")
Coordinator audit 2026-12-18 (logs/audit-1218), findings B1-B8.

## 1. PDF highlight saved with the page in view, not the selection's page (high)
PDFReaderContainerView+Highlights.swift ~68 and ~157 use
`viewModel.makeCurrentLocator()`. In `.singlePageContinuous` two pages are
often visible; selecting on the lower page stores the upper page: wrong "p. N"
and chapter in the Highlights list, wrong jump target, wrong page synced.
Build the locator from the selection's page (`event.anchor` `.pdf(page:…)`)
with `LocatorFactory.pdf(...)` in both the highlight and note paths.

## 2. Swiping down a note sheet silently discards the note (med)
ReadiumEPUBHost+Annotations.swift ~51 (`.sheet(... onDismiss: onCancel)`,
AddNoteSheet at medium detent) and the PDF note sheet
(PDFReaderContainerView+Highlights.swift ~100-149). Add
`.interactiveDismissDisabled` while the trimmed text is non-empty (Cancel
still works).

## 3. PDF note sheet details (low)
Same file: whitespace-only note is saved as a note (trim; empty → nil, and
Save disabled when empty if it's a note-only action); colour hard-coded
"yellow" — use the last chosen colour like EPUB does.

## 4. PDF highlight across a page break painted on the wrong page (med)
PDFViewBridge.swift publishSelection (~570-625): rects gathered from every page
but anchored to `firstPageIndex` and scaled by the first page's bounds, so the
page-N+1 lines are drawn near the top of page N. Minimal fix: keep only the
first page's rects (and the first page's text) so the highlight is correct on
that page; better if cheap: one highlight per page.

## 5. PDF highlight colours don't match swatches (ui)
PDFAnnotationBridge.swift ~106-124 `colorForName` maps to system
`UIColor.blue/.green`. Use the same palette as NamedHighlightColor /
HighlightPaintColor. Existing saved PDF annotations should repaint with the
new colours on reopen (check how they're restored).

## 6. Export (med/ui)
HighlightsSheet+Export.swift ~60-66: exported JSON has `bookTitle` = the
fingerprint, no author, `chapter` null everywhere, no position. Pass the real
title/author and a chapter map from `tocEntries`; add page (PDF) or
progression (EPUB) to ExportedAnnotation (additive; keep the importer
reading old files). ~85-89: when some highlights fail to load, the warning
alert and the share sheet are set in the same pass and one is dropped — show
the alert first and open the share sheet from its OK.

## 7. Highlight action card clips at large text (ui)
UIKitHighlightPopoverPresenter.swift ~215, ~266 (`cardContentSize` 320x380),
HighlightActionCardView.swift ~51. At accessibility text sizes the card
content is cut off. Make it scroll (ScrollView) and/or size to content up to
the available height; check default and AX5 sizes.

## Done when
- Tests for 1, 3, 4, 6 (locator page from anchor; trimmed note; cross-page
  rects stay on their page; export has title/chapter/position).
- Simulator screenshots: action card at default and AX largest; PDF blue/green
  highlight vs swatch. Name them in the report.
- Fast plan green; ReaderIntegration if you touch PDF reopen/restore.
