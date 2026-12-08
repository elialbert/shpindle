---
id: 0060
title: Edge tap on a link turns AND follows; 1/3-pt overscroll cancels drags
owner: claude-sonnet (coordinator t1b)
depends-on: 0051
branch: task/0060-tap-and-drag-correctness
---

# 0060 Tap and drag correctness (smooth reading)

The 0051 ReaderRender harness found two gesture bugs, marked as non-strict `XCTExpectFailure`:

- **(6) An edge-zone tap on a link both turns the page and follows the link.** 0051 narrowed the fixture link so
  the test would avoid it.
  - Decide one behaviour and make it consistent: **a tap on a link follows the link and does not turn the page**,
    as other readers do. Owner may flip this.
  - Route it through the existing tap pipeline (`ReaderTapObserver`, router, 0049 HUD tap).
  - Restore a fixture link that reaches into the edge zone, so the test exercises this.
- **(8) At font size 20 on an iPhone 17, the web view content is 747.0 pt in a 746.67 pt viewport.** That 1/3 pt of
  scroll cancels vertical drags.
  - Fix the root cause: the rounding in the paged layout or in the 0053 line-fit height, which uses
    `navigator.view.bounds.height`. Content must never exceed the viewport in paged mode, at any font size and on
    any device scale.
  - Add a guard: a unit test or a ReaderRender assertion across font sizes.

## Out of scope
Restore, open and position paths belong to 0058 (running in parallel); don't touch them.

## Acceptance
- Make the 0051 expected failures for (6) and (8) strict (remove `XCTExpectFailure`), and green.
- Fast plan, ReaderRender, and Task0049/Task0053/PageTurnResponderTests are green.
- The report lists the device checks.
