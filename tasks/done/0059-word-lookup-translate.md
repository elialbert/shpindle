---
id: 0059
title: Word lookup and translation from a text selection (iOS system features)
owner: claude-sonnet (coordinator t1b)
depends-on: 0058
branch: task/0059-word-lookup-translate
---

# 0059 Word lookup and translation

Owner (Eli, 2026-12-08): "word lookup and translation. if iphone has built in system support use that.
otherwise it would probably be fine to make it a shpindex online only feature"

iOS has system support for both, so this is **app-only with no shpindex work**:
- Dictionary: the system **Look Up** item (UIReferenceLibraryViewController, or the edit-menu "Look Up" that
  WKWebView provides). It works offline with the dictionaries installed on the device.
- Translation: the Apple **Translation** framework, with `.translationPresentation` (iOS 17.4+) and
  `TranslationSession` (iOS 18+). It works on-device once the language packs are downloaded.

## Do
1. Check what the reader's selection menu shows today. Readium's EPUB navigator plus our custom highlight actions
   may hide the system Look Up and Translate items; find out and record it.
2. Make **Look Up** and **Translate** available from a selection in reflowable EPUB, next to the existing
   highlight and note actions. Prefer the system's own items or UI. If the menu has to be custom, add explicit
   actions that present `UIReferenceLibraryViewController(term:)` and the Translation overlay for the selected
   text.
3. Optional (ask in the report, don't build): tapping a single word, or long-pressing it, opens Look Up directly.
4. PDF/FXL: say what works. PDFKit already provides Look Up and Translate; just don't break them.
5. Note the deployment target. If it is below 17.4, gate the Translation action with `#available` and hide it on
   older versions.

## Acceptance
- On the simulator: select a word, and Look Up and Translate appear and present system UI. Cover this with a UI test
  where feasible. At minimum, a unit test that the menu builder includes the actions.
- No regression to highlight/note actions or to the 0049 HUD tap. Fast plan green.
- The report covers device checks (offline dictionary, translation language download prompt) and the iOS version
  limits.

## Found (before this change)
The custom selection card was the only menu: colors, Copy, Note, Read (PDF: colors, Copy, Note). The stock
menu is suppressed in both readers (EPUB: `editingActions: []`; PDF: `SelectionMenuSuppressingPDFView`), so
there was no Look Up or Translate anywhere, PDF included. Both are now card buttons in EPUB and PDF.
