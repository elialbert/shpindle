---
id: 0235
title: PDF password retry, Book Details and team a11y fixes
owner: claude-sonnet (coordinator t1b)
depends-on: []
branch: task/0235-pdf-password-bookdetails
---

# 0235 PDF password retry, Book Details and team a11y fixes

## Why (Eli, 2026-12-18: "do a long pass over the shpindle ios app codebase. there are some bugs hiding, find and fix them. take a look for UI wonkiness and fix that as well")
Coordinator audit 2026-12-18 (logs/audit-1218), findings F1-F8.

## 1. Wrong PDF password traps the user (high)
PDFReaderContainerView.swift ~166: errorOverlay shows whenever errorMessage is
set; PDFReaderViewModel.swift ~143 `passwordRejected()` sets errorMessage while
needsPassword stays true, so a full-screen, button-less, hit-testable overlay
covers the password field. Don't show errorOverlay while `needsPassword`
(the prompt already shows the message inline). PDFPasswordPromptView: guard
`.onSubmit` with a non-empty password (Unlock is already disabled when empty).

## 2. Book Details
- BookDetailsViewModel.swift ~53: `hasCover = book.coverImagePath != nil`, but
  production never sets coverImagePath; covers live in CustomCoverStore
  (BookImporter.swift ~241). Button reads "Add cover…" for books with covers.
  Derive from CustomCoverStore and recompute after a cover swap.
- BookDetailsViewModel.swift ~47: Pages row reads `book.totalPageCount`, never
  assigned → always hidden. Set it when a PDF opens (page count known), or
  remove the row.
- ReadingStatusPicker.swift ~286-287: shows raw "2026-12-18". Format with a
  medium date style (parse ISO yyyy-MM-dd, fall back to the raw string).
- BookDetailsSheet.swift ~152: `.accessibilityElement(children: .combine)` on
  the header swallows the cover button for VoiceOver; use `.contain` or move
  the button out.

## 3. Team
- AnnotationThreadSheet.swift: reply field has `.submitLabel(.send)` with
  `axis: .vertical` and no onSubmit, so "send" inserts a newline. Use the
  default return label (the Send button sends).
- TeammateMarkersView.swift ~124: chip label "Teammate on this page" — name
  them ("Sara is on this page" / "2 teammates on this page").

## Done when
- Tests: wrong password keeps the prompt usable (no error overlay while
  needsPassword); hasCover true for a book with a stored cover; date format;
  teammate label.
- Simulator screenshot of a wrong-password retry and Book Details for a book
  with a cover, named in the report.
- Fast plan green.
