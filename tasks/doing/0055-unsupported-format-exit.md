---
id: 0055
title: "Bug: no way out of the unsupported-format reader screen"
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0055-unsupported-format-exit
---

# 0055: bug, no way out of the unsupported-format screen

Found by w0048 on the simulator on 2026-12-07. Opening a book in a format the reader can't render shows the unsupported-format screen. That screen has no HUD, and the back swipe doesn't work because the navigation bar is hidden, so the user has to kill the app. The swipe worked when the bar was temporarily shown.

`ReaderUnsupportedFormatTests` currently records this as an expected failure (XCTExpectFailure). Remove that once the bug is fixed.

## Acceptance
- The unsupported-format screen has a visible, accessible way back to the library. For example, show the nav bar or a Back/Close button on that screen, or make the back swipe work. The coordinator suggests a visible Close button plus a working back swipe; this is owner-may-flip.
- The normal reader keeps the hidden-HUD-on-open behaviour (0048/0049) unchanged.
- The UI test passes without the expected-failure mark, and a test covers the swipe or button exit.
- The Fast plan is green.
