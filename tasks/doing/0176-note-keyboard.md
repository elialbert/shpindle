---
id: 0176
title: Add Note opens the keyboard straight away
owner: claude (worker vreader-0176)
depends-on: none
branch: task/0176-note-keyboard
---

**Ask (Eli 2026-12-12).** "When I click a highlight after making one, to add a note, and then click the add note button, the keyboard doesn't come up automatically. But I think it could and should."

## Do
1. Find every path into the note editor: tap an existing highlight → Add Note; a fresh selection → highlight → Add Note; Edit Note on a highlight that has one; EPUB and PDF if both exist. Check the teammate/overlap sheets (0164/0166) too.
2. Make the note text field focused when the editor appears, so the keyboard comes up without a second tap. Use SwiftUI `@FocusState` (or `becomeFirstResponder` for UIKit). Set focus after the sheet/popover finishes presenting, not in `init`, so the keyboard doesn't fight the presentation animation or get dropped.
3. Editing an existing note: also focus, with the cursor at the end.
4. Don't break dismiss: swiping the sheet down or Cancel hides the keyboard and saves or discards exactly as today.

## Acceptance
- [ ] Tapping Add Note shows the keyboard with the cursor in the field, with no extra tap, on every path from step 1.
- [ ] A UI test (sim) asserts the note field has keyboard focus right after Add Note. Covers at least the tap-existing-highlight path and the new-highlight path.
- [ ] Fast green. Run ReaderIntegration if reader views are touched.
- [ ] Phone check written for Eli.
