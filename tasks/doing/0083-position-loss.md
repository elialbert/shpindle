---
id: 0083
title: Position loss on restore, rotation and font-size change
owner: claude (worker vreader-0083)
depends-on: none
branch: task/0083-position-loss
---

# 0083 Bug: the reader loses the reader's place

From the 0051 harness (logs/vreader-0051-report.md). Fix in this order:
1. After a restore, the saved position stays stale, so the next reopen lands on page 1.
2. Rotation drops to page 1.
3. Changing font size keeps the page *number*, not the place: after reflow, the first
   visible text should be the same text (locator/progression), not the same page index.
4. During a rotation reload, stale ink is drawn over a blank page.
5. An edge-zone tap on a link both turns the page and follows the link. A link tap
   should only follow the link.
Also from the harness: a 1/3 pt overscroll at font 20 cancels vertical drags.

## Work
- Check each one on current main first (some may be fixed by 0076–0081); list which still
  happen. Write a failing test, then fix it.
- Keep the 0081 line-fit fast path and the 0077 open snapshot working.

## Tests
UI/unit tests for each one you fix (restore → reopen, rotate, font A→B, link edge tap).
Report the ReaderRender open/reopen marks before and after.
