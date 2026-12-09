---
id: 0082
title: Highlights missing after reopening a book
owner: codex (coordinator t1b)
depends-on: none
branch: task/0082-reopen-highlights
---

# 0082 Bug: highlights don't show after reopening a book

`ReaderRenderFrameTests.testColdOpenAndReopenShowOnlyTheHighlightPage` fails with
"highlights on screen after reopen" = 0. The 0081 worker said it fails on main too, but
nobody checked. The 0051 harness also found "reopening in the same run loses highlights"
(logs/vreader-0051-report.md, bug 1). These are probably the same bug.

## Work
- Run the test on current main first and record whether it fails there, and how often.
- Find the root cause: are decorations re-applied before the navigator is ready, dropped
  by the 0077 open snapshot / 0081 fast path, or not reloaded from the store on a
  same-run reopen?
- Fix it so that highlights (and ink) show on the first page shown after a cold open and
  after a same-run reopen, for EPUB and PDF.

## Tests
- The ReaderRenderFrameTests test above passes 3/3.
- Add a same-run reopen case (open, highlight, back, reopen → highlight visible).
- Don't regress open speed: report the ReaderRender open marks before and after.
