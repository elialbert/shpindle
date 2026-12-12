---
id: 0174
title: Copy Logs button does nothing when tapped
owner: claude (worker vreader-0174)
depends-on: none
branch: task/0174-copy-logs-button
---

**Report (Eli 2026-12-12, phone on 858f9b57, after the #177 rebrand):** tapping Copy Logs does nothing. There's no visible reaction, and nothing is copied that he can tell. The task asks you to find out why.

## Do
1. Find the Copy Logs button (diagnostics/settings), and trace the tap → log collection → `UIPasteboard` path. Check these suspects:
   - The tap is swallowed (button style inside a List/Form row, a disabled state, or an overlay).
   - Log collection fails or returns empty after the rebrand (OSLogStore subsystem changed from the old name to `com.elialbert.shpindle`, or store access throws, and the error is ignored silently).
   - It runs off the main actor and the result is dropped.
   - The pasteboard is written but there's no feedback.
2. Fix it, and give visible feedback: a "Copied N lines" toast/checkmark, or an error message saying why it failed. A silent failure isn't acceptable.
3. Make sure the copied logs include the previous subsystem's entries if there are any, as well as the current one's.
4. Add a unit test for the log-collection and formatting path, and a UI or ViewInspector-style test that the tap triggers the copy, where that's feasible.

## Acceptance
- [ ] Root cause named in the report.
- [ ] Tap → pasteboard gets non-empty text with the "Shpindle diagnostics" header, and visible confirmation appears.
- [ ] Tests added; Fast green.
- [ ] Phone check for Eli: tap Copy Logs → confirmation shows → paste into Notes shows the logs.
