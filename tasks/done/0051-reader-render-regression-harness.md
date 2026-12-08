---
id: 0051
title: Reader render regression harness (real web view, decorated fixture book, frame-sequence assertions)
owner: claude-sonnet (coordinator t1b)
depends-on: 0050
branch: task/0051-reader-render-regression-harness
---

# 0051 — Reader render regression harness

## Why

Eli kept finding page-turn, ink and gesture bugs on the phone that the test suite missed: 0049 (HUD dead after paging onto a highlight), 0050 (open shows page N, then visibly turns to N+1, ink flashes), #52 (reopen lands one page back). They share three traits that the current tests mock away:

1. a **real Readium WKWebView** (navigator JS, pagination, decorations),
2. a **real EPUB with highlights, ink, images and links** on known pages,
3. **timing**: the end state is right but the intermediate frames are wrong.

Eli approved (2026-12-07) building a harness that exercises that layer.

## Deliverables

1. **Fixture book** in `vreaderUITests` (or a shared test-resources bundle):
   - a small EPUB under our control (self-authored, so no licensing issues);
   - a long chapter that forces pagination recalculation, images, internal links;
   - seeded state on known pages: regular highlights, ink strokes, a saved reading position mid-chapter.

   Add a launch argument or environment variable that loads this book plus its seeded annotations into a clean library.
2. **Visible-page recorder** (DEBUG / UI-test builds only):
   - Log every location the navigator *displays*, plus each ink/decoration draw and clear with its page, in order.
   - Expose the log to XCUITest, e.g. via a hidden accessibility element or a file the test reads. Zero cost in release builds.
3. **Frame-sequence assertions**. Tests fail if, between "open" and "settled", the reader shows any page except the restore target, or draws ink for a page that isn't the one shown. Cover:
   - cold open, and reopen of a book left mid-chapter;
   - reopen onto a page with ink, and onto a page with a highlight;
   - rotation, and font-size change;
   - background → foreground.
4. **Gesture tests on decorated pages**. On the simulator, run tap, swipe and long-press over a highlight, ink and a link, then on a plain page. After each one, assert that:
   - the HUD still toggles;
   - paging still works.

   This guards 0049.
5. **Pre-deploy smoke plan**. Add a test plan (`TestPlans/ReaderRender.xctestplan` or a target in the Fast plan) with a runtime of **under ~5 min on the Air**. Document it in AGENTS.md as the required check before any phone deploy while `ci` is off.

## Rules

- The 0050 fix is the first behaviour locked down: the frame-sequence test for "reopen onto an ink page" must pass on main after 0050.
- Before relying on each new assertion, prove it would have caught a regression:
  - revert the 0049 fix locally and show the gesture test fails;
  - do the same for 0050 and the frame-sequence test.
- Don't add sleeps as synchronisation. Wait on recorder events or expectations with timeouts.
- Keep the Air's disk in mind (~97% full): no large fixture assets, and clean DerivedData for this worktree at the end.
- Report what still can't be caught automatically (one-frame visual flicker, perceived jank).

## Acceptance

- The fixture book, recorder, frame-sequence tests and gesture tests are merged, and they are green on the Air.
- The revert experiments are documented in the report.
- The ReaderRender plan runs in under 5 minutes, and AGENTS.md references it.
