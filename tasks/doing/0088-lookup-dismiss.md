---
id: 0088
title: Look Up sheet dismisses itself the first time
owner: claude (worker vreader-0088)
depends-on: none
branch: task/0088-lookup-dismiss
---

# 0088 Look Up sheet dismisses itself the first time

Eli on the phone (build ec61067b, EPUB, 2026-12-09): selected a word as usual, tapped
Look Up in the edit menu. The dictionary sheet appeared for about a second, then the sheet
and the menu vanished and he was back on the plain reading page. A second Look Up worked.

The cause is unknown. Likely candidates: something that runs late after the selection
(a deferred highlight refresh or reload, a position save or restore, a reveal or cover
change, a chrome toggle from the tap) that clears the selection, reloads the web view, or
re-presents or dismisses a view controller, taking the presented
UIReferenceLibraryViewController with it. Note that the first attempt fails and the second
succeeds: look for one-shot work scheduled after open, the first selection, or the first
chrome change.

1. Reproduce: open a book, select a word soon after open, Look Up. Find what dismisses the sheet.
2. Fix the root cause so system sheets launched from the selection menu (Look Up, Share,
   Translate) stay up until the user dismisses them.
3. Small: the "paste log" / copy-log button in debug or settings does nothing when the log
   is empty. Give feedback (e.g. "No log lines yet").

## Tests
A test that fails before the fix: e.g. present a sheet from the reader (or simulate the
lookup presentation) right after open and check that it is still presented after the
deferred work settles. Fast plan passes.
