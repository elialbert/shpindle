---
id: 0121
title: Deleting a book crashes the library (UICollectionView item count) + 9 UI tests red on main
owner: claude-sonnet (worker vreader-0121)
depends-on:
branch: task/0121-library-delete-crash-ui-red
---

# 0121 — Library delete crash and the UI tests that fail on main

0109 (#121) found 10 UI tests that fail on unmodified `origin/main` (9a22991a), and the same on 2690ad3d (see factory `logs/vreader-0109-report.md` "Gates"). Most of them touch Library/Settings screens, which 0106, 0108 and 0110 just changed.

## 1. Product bug first: deleting a book crashes the app
`DeleteConfirmationTests/testDeleteLastBookShowsEmptyState` and `testDeleteRemovesBookFromList` crash with `-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]` when a book is deleted from the library. This can probably happen on the phone too.

Find the root cause. Likely causes: the data source count and a batch/diffable update disagree, e.g. the library list or grid is rebuilt from two sources, there's a Continue Reading section (0106), or the item is removed twice. Fix it at the data-source level, not by reloading everything. Add a unit or UI test that crashes on the old code.

## 2. The other eight failures
Make each one green. Decide per test whether the test or the app is wrong, and say which in the report. Don't delete or skip tests; changing assertions to match intended new UI is fine. Cite the task that changed the UI.
- `GlobalAccessibilityAuditTests/testAX5AuditLibraryAndReaderChrome`, `testDarkModeAuditAllScreens` ("Books should appear…"; also a hitRegion audit failure under load)
- `LibraryEmptyStateTests/testNavigationTitleIsLibrary`
- `NavigationFlowTests/testBackAsSoonAsPageAppears`
- `ReaderLoadingLabelTests/testLabelShowsPercentOnceLocationKnown`
- `ReaderSettingsTypographyTests/testLargestBrightnessHeaderFitsAndResets`
- `Task0022OverlayDismissTests/testChromeOverlaysEPUBTextWithoutMovingIt`

`SettingsRootTests/testSettingsRootAndCopyLogs` belongs to 0112. Skip it if 0112 has merged; otherwise fix it here and note the overlap.

## Gates
- Delete crash: a regression test, plus the root cause explained in the report.
- Each listed test passes 3 runs in a row on your sim. Fast plan is green. Every xcodebuild runs via `guirun buildq`.
- Phone check: delete a book from the library (and the last remaining book) with no crash.
