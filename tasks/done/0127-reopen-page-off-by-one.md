---
id: 0127
title: Reopening a book after a long absence sometimes lands one page off
owner: claude-opus (worker vreader-0127)
depends-on:
branch: task/0127-reopen-page-off-by-one
---

# 0127 — Off-by-one page on reopen after a long absence

Eli, on the phone (2026-12-10, build around 2a559dfa): "hard to be sure but im getting the feeling that often when i open my book after a longer absence, the page is off by one". Follow-up: "i could swear ive had both one before and one after".

**The page is off in both directions**, one before and one after. That argues against a consistent saved-from-the-wrong-edge bias. It points to rounding or snapping at a page boundary (progression → page, or column edge), or to two competing restores where whichever lands last wins (local vs synced position, fallback vs real restore). Prioritise suspects 1, 3, 5 and 6, and test both directions.

"After a longer absence" points to a cold start: the app was killed, the WKWebView was torn down, or a sync pull happened in between. It doesn't seem to happen on a quick back-and-forth. This is a root-cause task. Confirm the cause with a test or a diagnostic trace before fixing anything.

## Suspects (check each and rule it in or out with evidence)
1. **Restore by progression/totalProgression instead of the CFI or DOM range:** after a fresh layout, a progression lands on the neighbouring page boundary.
2. **Saved locator taken from the wrong edge:** the last-visible text vs the first-visible text, or the locator saved during a page-turn animation.
3. **Rounding at a column boundary:** text that starts exactly at a column edge snaps to the previous or next page. Paged EPUB uses CSS columns.
4. **Layout changes between save and restore:** a font or settings sync (0111 prefs sync), rotation, safe-area or chrome insets, or the "time left" bar changing the viewport height, so the same locator paginates differently.
5. **A sync pull of a remote position:** a position from another device, or our own position echoed back from the server with a slightly different locator. It overwrites the local one, or the 0123 position-offer flow auto-applies it.
6. **The reopen-page fallback path (0109/0114):** the cover/fallback restore shows a neighbouring page when the restore is slow, which happens on a cold start.

## Required
- Find the actual cause. Add a DEBUG/diagnostic log of the saved locator, the restored locator and the resulting first-visible text on reopen, so the cause can be confirmed on the phone if it's not reproducible in the simulator.
- Fix: on a cold reopen, the first visible text must be the same as when the book was closed, for EPUB (paged) and PDF.
- Tests: a reader-render test that saves at page N, tears the reader down fully (cold path), reopens, and asserts the same first visible text. Cover the cases of a mid-chapter page and a page whose text begins exactly at a column boundary. Add a unit test for whichever suspect is the cause.
- No synthetic CPU load on the shared mini.

## Phone check
Read to a recognisable page, note its first line, force-quit the app, wait, reopen. The same first line should be at the top. Repeat with a sync from another device in between.
