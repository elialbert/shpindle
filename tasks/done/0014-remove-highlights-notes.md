---
id: 0014
title: Intuitive way to remove (and edit) highlights and notes
owner: agy
depends-on: 0010 (merged)
branch: task/0014-remove-highlights-notes
---

# 0014 — Remove highlights and notes

## Problem (owner, 2026-12-06, on the phone after 0010)

Highlighting now works, but there is no intuitive way to remove a highlight
or a note. The owner wants that.

## What already exists (start here; reuse, don't build a parallel path)

The Readium pipeline already has most of this. `EPUBHighlightJS` /
`EPUBHighlightBridge` are the **legacy** engine (0012 removes them): don't
touch or reuse them.

- Tap on highlight: `ReadiumDecorationHighlightAdapter.swift`
  (`observeDecorationInteractions` posts `.readerHighlightTapped`) →
  `ReadiumEPUBHost+Body.swift` `.unifiedHighlightPopoverPresenterIfAvailable`
  → `HighlightPopoverModifierBody` / `HighlightPopoverActionRouter` /
  `HighlightActionCardView` (+ `Subviews`, `HighlightPopoverDeleteConfirm`).
  The card already offers recolour, note add/edit, Copy/Share/Delete, confirm.
- Removal: `HighlightCoordinator` posts `.readerHighlightRemoved`;
  persistence is `PersistenceActor.removeHighlight`, `updateHighlightNote`,
  `removeAnnotation` (hard delete).
- Lists: `Annotations/HighlightsSheet` (+`Delete`), `NotesDeleteRow`,
  `NotesDeleteConfirm`, `NotesActionMenu` (custom swipe drawer and ⋯ menu on a
  ScrollView + LazyVStack, not a List).

**First, find out why this failed or felt undiscoverable on the device**
(does the tap reach the card at all on Readium? is the card reachable but
unclear? does the tap also turn the page?) and record it in the report.
Then fix and refine below.

## Wanted (Readium EPUB reader; defaults below are owner-may-flip)

1. **Tap an existing highlight** → the existing `HighlightActionCardView`
   opens for it: colour swatches with the current colour marked (tap to
   recolour), **Note** (add/edit), and Delete relabelled **Remove highlight**
   (trash icon). Removing unpaints it at once. Keep Copy/Share.
2. **Highlight with a note:** the card shows the note text with **Edit** and a
   new **Delete note** action (today the only way is to empty the text and
   save). Deleting the note keeps the highlight (`updateHighlightNote` → nil).
3. **Confirm only when text would be lost:** removing a highlight that has a
   note asks for confirmation; removing one without a note does not. Same rule
   in the card and the sheet. Update `HighlightPopoverActionRouterTests` and
   `HighlightsSheetDeleteTests`, which assert always-confirm today.
4. **Annotations sheet:** keep the swipe drawer and ⋯ menu, and add a
   long-press context menu with the same actions. Tapping a row still jumps to
   it. **In the Notes filter, deleting a note that belongs to a highlight
   deletes only the note** and keeps the highlight (today
   `HighlightsSheet+Delete.swift` deletes the whole highlight). The Highlights
   filter still removes the whole highlight.
5. **Undo: deferred** (hard delete; re-adding would mint a new id). No toast.
6. No tombstone, no SwiftData migration, no sync changes: use the existing
   PersistenceActor calls.

## Tap conflict (must fix)

`ReadiumReaderCoordinator.swift` forwards `didTapAt` to
`ReaderTapZoneRouter.dispatch` unconditionally; the router suppresses taps
only while the selection popover is up, not the highlight card. Check whether
Readium 3.9.0 suppresses `didTapAt` when a decoration activates, and whether
the tap that dismisses the card leaks through. A tap on a highlight in the
left, centre or right zone must open the card only: no page turn, no chrome
toggle. Dismissing the card must not turn the page either.

## Scope

- In scope: the shared popover/card and annotations-sheet components and
  their tests (other engines see the same card changes); the Readium tap path.
- Verification is Readium-only.
- Out of scope: standalone `AnnotationNote` editing (notes not attached to a
  highlight), undo, sync, the legacy engine.

## Done when

- Swift Testing unit tests for: conditional confirm (card + sheet), Delete
  note keeps the highlight, Notes-filter delete removes only the note, tap
  router suppresses page turn / chrome toggle while the highlight card is up.
- XCUITests, modelled on
  `vreaderUITests/Verification/Task0010ReadiumSelectionMenuTests.swift`
  (seed `.epubFixture`, launch arg
  `-com.vreader.featureFlags.readiumEPUBEngine YES`), added to
  `TestPlans/Verification.xctestplan`:
  - tap highlight → card → recolour persists after reopen;
  - tap highlight → Remove highlight → gone after reopen;
  - add note via the card → edit → Delete note → highlight survives reopen;
  - delete in the Notes list removes the note only;
  - tapping a highlight in left / centre / right zones neither turns the page
    nor toggles the chrome.
- Screenshots of the card (with and without a note) and the list swipe
  action.
- App builds; affected suites pass via `scripts/run-tests.sh <suite>`.
