---
id: 0248
title: Updates conversation view - thread, context, page number and reply inline
owner: claude (worker vreader-0248)
depends-on: []
branch: task/0248-updates-conversation-view
---

# 0248 Updates: conversation view

## Why
Eli (2026-12-21): Updates is for async conversation. He leaves a note, Sara replies the next day, he opens Updates. Today the expanded row lists notes and highlights but gives little context, and replying means going into the book. He wants a conversation view inside Updates: "try and show page # as well, which i understand might be a challenge. but seems worth it".

## What
Inside the Updates sheet, tapping a teammate note, or a reply to one of his notes, shows a **conversation view**: a pushed subview or detail sheet within Updates, not the reader. It shows:
- **Header:** book title, chapter name, and **page number** using the same labels the reader's scrubber and Go to page use (`ReaderPageMap`: print page-list labels when the EPUB has them, else Readium positions; PDF page labels).
  - Resolve the label from the annotation's locator (totalProgression / href+progression) without opening the reader UI.
  - Cache the page map per book (it is Codable) so this is cheap after the first time.
  - If the map isn't available yet, build it in the background and fill in the label when ready; show the chapter only in the meantime, with no spinner jank.
  - The label must match what the reader would show at that spot. Write a test against a fixture.
- **Context:** the quoted passage. If cheap, a sentence or two around it, pulled from the EPUB resource text and clearly de-emphasised. Skip the surrounding sentences for PDF or if they are costly, and say so in the report.
- **Thread:** the whole thread in order (original note and every reply, author names and times), reusing `AnnotationThreadModel`/`AnnotationThreadView` logic where possible rather than duplicating it.
- **Reply box:** posts a reply exactly like replying in the reader does (same model and sync path as task 0227). The new reply appears in the thread at once.
- **"Show in book":** uses the existing 0245 deep link (`onOpenNote`). Task 0247 is making that link a visit with "Back to Updates", running in parallel, so don't touch the opener or reader.
- **Read state and navigation:** viewing a conversation marks that row read. Back returns to the list at the same scroll spot.
- **Spoilers:** a teammate note ahead of the reader is still reachable only via the existing "ahead of you" toggle. The conversation view for an ahead note shows an "Ahead of you" tag.
- **Accessibility:** VoiceOver reads the header (book, chapter, page), then the thread in order. The reply field is labelled.

## Gates
- Unit test: page label for a locator matches the reader's label (EPUB with page-list, EPUB without, PDF).
- UI test: Updates → row → note → conversation shows page label + thread; post a reply → it appears; Back → list.
- Existing UpdateCenter UI tests and 0245 deep-link tests pass; Fast plan passes.
- Perf: opening Updates must not build page maps synchronously; the list stays as fast as today.
