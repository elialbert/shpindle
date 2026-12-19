---
id: 0237
title: Note keyboard floats over the page instead of reflowing it
owner: claude (worker vreader-0237)
depends-on: []
branch: task/0237-note-keyboard-overlay
---

# 0237 Note keyboard floats over the page instead of reflowing it

## Why
Eli (2026-12-19): "when i add or edit a note, when the keyboard pops up, it doesn't float over
the text, but rather displaces it, which reflows the text. so i can no longer see the highlight.
then when i save it undisplaces and the highlight shows again. can the keyboard float over
instead?"

Likely cause (unconfirmed): the reader container (SwiftUI host around the Readium EPUB
navigator / PDF view) respects the keyboard safe area, so when the note field focuses
(`NoteFieldAutoFocus`, task 0176) the reader is resized, the EPUB repaginates, and the
highlighted passage moves off screen. On save the keyboard hides and the page reflows back.

## Do
1. Find every surface that edits a note while the reader is visible: highlight popover card
   (`UIKitHighlightPopoverPresenter`), popover sheet form (`HighlightPopoverModifierBody`),
   `AddNoteSheet`, `AnnotationEditSheet`, `AnnotationThreadSheet` (replies) — EPUB and PDF.
2. Make the keyboard overlay the reader: the reader content must not resize, re-layout or
   repaginate when the keyboard shows or hides (e.g. `.ignoresSafeArea(.keyboard)` on the
   reader container / host, or stop UIKit keyboard-inset adjustment on the navigator's
   scroll views — pick what actually stops the resize). The note field itself must stay
   visible above the keyboard (the sheet/card may move; the book page must not).
3. Don't change the text fields in other screens (library search, settings, account, Go to page).

## Done when
- With a highlight on screen, opening add-note / edit-note and typing leaves the page's
  layout and the highlight's position unchanged; saving or cancelling causes no reflow.
- The note field stays visible above the keyboard on the smallest supported phone.
- A test pins it: preferably a UI test asserting the highlighted text's frame (or the reader
  view's frame / current page locator) is unchanged across keyboard show/hide; at minimum a
  unit test on whatever modifier/flag does it.
- Screenshots: `note-keyboard-epub.png` (keyboard up over a highlighted EPUB page),
  `note-keyboard-pdf.png` (same for PDF, if PDF had the bug).
