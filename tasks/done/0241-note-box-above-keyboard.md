---
id: 0241
title: New-note text box ends right above the keyboard instead of under it
owner: claude (worker vreader-0241)
depends-on: []
branch: task/0241-note-box-above-keyboard
---

# 0241 New-note text box ends above the keyboard

## Why
Eli (2026-12-20, after 0239 + 0240 deployed, 4.0.12): "both last fixes look good. for new notes,
make the text box for the note end right above the keyboard instead of underlapping it?"

So when writing a new note, the bottom of the note text box currently sits under the keyboard.
After 0240, a new note is written in the highlight card (UIKitHighlightPopoverPresenter +
HighlightActionCardView; the card is re-presented above the passage when editing won't fit) or in
AddNoteSheet (selection menu → Note), and in the PDF note sheet.

## Do
1. On the simulator (iPhone 17 Pro), find which new-note editors' text box underlaps the
   keyboard: highlight card → Add a note (passage at top, middle and bottom of the page),
   selection menu → Note (EPUB and PDF). Screenshot before.
2. Make each text box's bottom edge end just above the keyboard (small gap, ~8 pt), with Save and
   the other buttons still visible and tappable. The box may grow to fill the space down to the
   keyboard if that's the natural fix; it must not shrink below a usable 3 lines.
3. Keep 0237 (page doesn't move under the keyboard) and 0240 (keyboard stays up, no loop; card
   placement) behaviour and tests green.
4. Note the parked P2 in factory NOTES (lastKeyboardHeight cached without window height): if the
   fix touches that cache, key it by window height while there.

## Done when
- A UI test per editor asserts the text box's maxY ≤ keyboard minY (and Save is hittable) with
  the keyboard up. Before/after screenshots in the report.
- Task0237*, Task0240* classes and Fast plan pass.
