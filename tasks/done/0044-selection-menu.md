---
id: 0044
title: Selection menu gets out of the way while dragging; add Copy
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0044-selection-menu
---

# 0044 — Selection menu: move aside while dragging, add Copy

Eli 2026-12-07: "as i select and then drag a selection to expand it, the wee box
with the options has to get out of the way. and also, that box needs a "copy" button"

## Wanted
- The reader's text-selection menu (highlight / note / etc.) hides while a
  selection handle is being dragged (or the selection is changing) and re-shows
  when the drag ends.
- When shown, it is placed so it doesn't cover the selection or its handles
  (flip above/below as needed, stay on screen).
- New Copy action: copies the selected text to the pasteboard, with a brief
  confirmation, then dismisses the menu.
- EPUB (Readium) and PDF.

## Done when
- Build passes and Fast is green. Unit tests for the menu state (hidden during
  drag, placement flip) and Copy.
- Simulator screenshot of the menu with Copy, placed clear of the selection.
