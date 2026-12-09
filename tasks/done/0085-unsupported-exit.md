---
id: 0085
title: Unsupported-format reader screen has no exit
owner: codex (worker vreader-0085)
depends-on: none
branch: task/0085-unsupported-exit
---

# 0085 Bug: you can't leave the unsupported-format screen

Found by w0048 (2026-12-07). When a book can't be opened, the reader screen shows no HUD
and the back swipe fails (the nav bar is hidden), so you have to kill the app. Seen in the
simulator only.

## Work
- Show a clear error with a visible Close/Back button, and make the back swipe work.
- `ReaderUnsupportedFormatTests` records this as an expected failure: flip it to a
  normal pass.

## Tests
A UI test that opens an unsupported file, taps Close and lands on the library. Also check
the back swipe.
