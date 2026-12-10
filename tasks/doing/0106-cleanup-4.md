---
id: 0106
title: Cleanup epic 4 — small UI and settings leftovers
owner: claude-sonnet-5-5 (worker vreader-0106)
depends-on: 0105
branch: task/0106-cleanup-4
---

# 0106 — Cleanup epic 4: small UI and settings leftovers

These are older review P3s that are still open (`logs/` is not in the repo, so the items are listed here). **Verify each item on current main first.** If an item is already fixed or no longer applies, say so in the report and skip it.

## Wanted
1. **Library header spacing.** After #113, the "All books" header has about 10 pt above and below the title (it used to be 0 and 14), so the title may sit low.
   - Tighten the top inset so the header sits as it did before #113, while keeping the 44x44 pt sort hit area clear of the Continue Reading rail.
   - Baseline-align the title and the sort label.
   - Make `LibrarySortHeaderLayoutTests` catch the list-mode case as well. Today only the grid case fails on the old code.
2. **Reader bottom chrome.** Body text shows through the translucent bottom reader bar (scrubber, progress labels, toolbar). If this is still true, give the bar an opaque or blurred background that matches the reader theme (paper, dark, and the others).
3. **Reader settings.**
   - Debounce the line-spacing slider, as the other sliders are, if it isn't already.
   - Check whether the search coordinator's `setup()` fires again before `waitUntilIdle`, and fix that if it is real.
4. **Settings / account (0041 P3s).**
   - Remove orphaned profile passwords from the Keychain if the profiles JSON fails to decode.
   - Don't show an empty Account section when Shpindex sync is nil.
   - Reset the "Logs Copied" confirmation after a couple of seconds.
   - Remove `NSAllowsArbitraryLoads` unless something still needs it. If something does, add a narrow exception plus a comment saying why.
   - Remove leftover WebDAV Keychain and UserDefaults entries once, on launch.
5. **Library grid.** Grid view has no Missing badge for books whose file is missing. List view has one; match it.
6. **Ink toolbar (0006b P3s).**
   - The ink draw toolbar is 11 pt taller than the 86 pt chrome; make them match.
   - Replace the time-based `waitForSettledReaderFrame` in the Task0022 gesture test with a condition-based wait.

## Constraints
- Only small UI and settings changes. Do not touch the Shpindex sync code, the position offer code, or the annotation sync code.
- Do not change the reader's pagination or layout.

## Gates
- The Fast test plan passes (re-run it after any rebase). `--plan ReaderRender` passes.
- New or changed tests for items 1, 4 and 5.
- Simulator screenshots in light (`-readerTheme paper`) and dark (`-readerTheme dark`) of:
  - the library header, in grid and list modes;
  - the reader with chrome shown.

## Report
For each item: fixed, already fine, or skipped with a reason. Include the tests run and phone-check steps for Eli.
