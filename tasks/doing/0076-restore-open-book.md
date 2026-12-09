---
id: 0076
title: Relaunch restores the open book instead of the library
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: 0072
branch: task/0076-restore-open-book
---

# 0076 Restore to the open book on relaunch

## Why
Eli (2026-12-09, phone): "if im reading a book, app should restore to book view, not library." After the app is killed/evicted while a book is open, it relaunches into the library.

## Scope
1. Persist "book currently open" (book id) when the reader is presented, clear it when the user closes the reader back to the library. On cold launch, if set and the book still exists, open the reader directly (library stays underneath so back works) at the saved position (existing position restore).
2. If the book is missing/deleted/fails to open, fall back to the library silently and clear the flag.
3. Don't break UI tests that expect a library launch: honour existing launch arguments / test hooks (add a launch arg to disable restore if needed and use it in the UI test base).
4. Works for every format the reader supports (EPUB/Readium, TXT, PDF…); note any skipped.

## Gates
- Unit tests for the persistence/decision logic; one UI test: open book → terminate → relaunch → reader shown.
- Fast plan green.
