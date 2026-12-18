---
id: 0234
title: Library, import and settings UI fixes
owner: claude (worker 0234)
depends-on: []
branch: task/0234-library-ui-fixes
---

# 0234 Library, import and settings UI fixes

## Why (Eli, 2026-12-18: "do a long pass over the shpindle ios app codebase. there are some bugs hiding, find and fix them. take a look for UI wonkiness and fix that as well")
Coordinator audit 2026-12-18 (logs/audit-1218), findings C1, C2, D3-D8, A1-A3, A7.

## 1. "Open in Shpindle" / share-sheet imports fail silently (med)
FileURLImportRouter.swift ~57-62 (unsupported extension → no-op), ~73-84
(errors only logged); ShpindleApp.swift ~279-282 builds the router with no
reporter. Show the same error UI the in-app importer uses
(libraryViewModel error / toast) for unsupported types and failed imports.

## 2. Update center "new shared book" (med)
UpdateCenterView.swift ~52-62, ~126-131; LibraryView.swift ~229-249. Tapping a
"Sara added 'X'" entry shows the `.missingBook` alert "'X' was removed from
this device" — wrong for a never-downloaded book. Give `.sharedBook` its own
path: open the Shpindex library directly (or copy "Not downloaded yet").
"Open Shared Library" dismisses one sheet and presents a sibling sheet in the
same transaction (and an alert is dismissing) — present the second from the
first's onDismiss so it reliably appears.

## 3. Rejected upload sticks in Settings forever (med)
ShpindexBookUploader.swift ~264-267 keeps `.rejected` entries with
`failed = true`; `nextDue` (+Queue.swift ~42-46) skips failed entries so the
`candidate == nil → remove` branch (~228-232) never runs;
ShpindexAccountView.swift ~111-117 shows "N couldn't upload" with no way to
clear it, even after deleting the book. Remove failed entries whose upload
candidate is gone; let a re-import of the same key clear `failed`. If cheap,
name the book(s) in Settings.

## 4. "Remove download" refusal gives the wrong reason (med)
LibraryViewModel.swift ~240-247 shows "Close the book and try again" for every
failure; ShpindexDeviceLibrary.swift ~197-202 also refuses while reading
changes are unsynced (offline). Return a reason and show "This book has
reading changes that haven't synced yet. Try again once you're online." for
that case.

## 5. Library small UI
- Library search with no matches shows a blank page
  (LibraryView+Body.swift ~31-97): show `ContentUnavailableView.search(text:)`.
- "See all" on the Continue reading rail looks like a link but does nothing
  (ContinueReadingRail.swift ~64-71): make it switch the library sort to last
  read and scroll to the list, or remove it.
- List row VoiceOver hint always "Double tap to open" even for a
  not-downloaded book (LibraryView+Body.swift ~146 vs grid ~59): match grid.
- Library progress can be stale right after closing a book
  (LibraryView.swift ~108-115 reloads on reappear; ReadiumEPUBReaderViewModel
  closeAndFlush saves after; LibraryViewModel.markBookAsJustRead ~357 only
  sets lastReadAt): reload/patch that book's progress on `.readerDidClose`.

## 6. Reader page label (ui)
- ReaderPageMap.swift ~115-132: after Go to page N the chrome often reads
  "Page N-1" (floor lookup of the column start, which Readium snaps before the
  position boundary). Label by the entry that starts within the visible
  column (or keep the requested page until the next user turn). Verify in the
  simulator: Go to page 120 → label reads 120.
- ReaderPageMap.swift ~131-138: with a print page-list, "Page X of M" uses the
  entry count; use the last entry's label when numeric (or drop "of M").
- ReaderMarginInfo.swift percentText rounds, showing "100%" with pages left:
  floor, 100 only at the end.
- ReaderScrubber.swift: no VoiceOver adjustable action. Add
  `.accessibilityAdjustableAction` stepping one page-map entry (or 1%).

## 7. Added 2026-12-18 (third audit pass)
- Offline sign-out shows a red "Couldn't reach the sync server" under the
  sign-in form after sign-out worked: ShpindexSyncCoordinator.swift ~383-406
  (logout catch sets lastError; success block never clears it), shown at
  ShpindexAccountView.swift ~22-25. Clear lastError once signed out locally.
- EPUB with no/blank dc:title imports as "Untitled": EPUBParser.swift ~338,
  MetadataExtractor.swift ~73-77 (filename fallback only when parsing throws).
  Treat missing/blank title as absent and use the filename-derived title.
- Tests for both.

## Done when
- Tests for 1, 3, 4, 6 (page label after goToPage, print-label total, margin
  percent, scrubber adjust) and the stale-progress reload.
- Simulator screenshots of the empty library search and the update-center
  shared-book tap, named in the report.
- Fast plan green; ReaderIntegration plan green (touches reader page labels).
