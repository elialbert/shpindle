---
id: 0014
title: Intuitive way to remove (and edit) highlights and notes
owner: unassigned
depends-on: 0010 (merged)
branch:
---

# 0014 — Remove highlights and notes

## Problem (owner, 2026-12-06, on the phone after 0010)

Highlighting now works, but there is no intuitive way to remove a highlight
or a note. The owner wants that.

## Wanted (Readium EPUB reader; owner may flip the details)

1. **Tap an existing highlight in the page** → the selection card (or a small
   variant of it) opens for that highlight, showing: the colour swatches with
   the current colour marked (tap another colour to recolour), **Note** (add or
   edit the note on it), and a clearly labelled **Remove highlight** action
   (trash icon). Removing unpaints it at once.
2. **A highlight with a note:** the same card shows the note text with
   **Edit** and **Delete note**. Deleting the note keeps the highlight;
   removing the highlight removes its note too (confirm only in this case,
   since text would be lost).
3. **Annotations sheet (Highlights / Notes lists):** swipe-to-delete on each
   row plus a context-menu **Delete**, and tapping a row jumps to it (keep the
   jump if it exists already).
4. **Undo:** after a removal, a short "Highlight removed · Undo" toast for a few
   seconds. Owner may drop this if it costs much.
5. Deletions persist across reopen and go through the existing annotation
   store (soft delete / tombstone if the model has one, so later sync sees
   the delete).

## Investigate first

- What upstream already offers: there may be a delete path in the annotations
  list, the legacy EPUB container, or `EPUBHighlightJS`/`EPUBHighlightBridge`
  (tap-on-highlight handling). Reuse it rather than building a parallel path.
- How Readium reports taps on decorations (`DecorableNavigator` /
  `observeDecorationInteractions`) and how that interacts with
  `ReaderTapZoneRouter` (a tap on a highlight must not also turn the page or
  toggle the chrome).

## Done when

- UI tests (XCUITest on the bundled fixture is fine): tap highlight → card →
  recolour persists; tap highlight → Remove → gone after reopen; add note via
  tapped highlight → edit → delete note keeps highlight; swipe-delete in the
  Notes list removes it.
- Tapping a highlight does not turn the page or toggle the chrome.
- Screenshots of the tapped-highlight card (with and without a note) and the
  list swipe action.
- App builds; affected suites pass.
