---
id: 0048
title: UI tests start with the HUD hidden, like the shipped app
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0048-ui-tests-hud-as-shipped
---

## Why
Since 0045 (PR #50) books open with the HUD hidden. To keep old UI tests
working, DEBUG builds gained a `--reader-chrome-visible` launch argument and
the UI test launch helper adds it by default, so most UI tests open books with
the HUD already shown. Only tests passing `--reader-hud-as-shipped` run the real
behaviour. Eli (2026-12-07): the tests should match the way the app actually works.

## Scope
- Remove the default `--reader-chrome-visible` from the UI test launch helper,
  and remove `--reader-hud-as-shipped` (it becomes the only behaviour).
- Remove the `--reader-chrome-visible` launch argument from the app, unless a
  test genuinely cannot work without it (then explain in the report).
- Update every UI test that drives the HUD to open the book and tap to show
  the HUD first, the way a user does (a shared helper such as `showHUD()` that
  taps the centre and waits for a HUD control is fine).
- While there: fix or explain the `testPageGesturesWhileChromeIsVisible` flake
  (NOTES 0045 follow-ups).

## Done when
- No UI test relies on a test-only HUD state; `grep` for the old launch
  arguments finds nothing.
- Build green; Fast plan green; every UI suite that touches the reader HUD,
  ink toolbar, search, TOC, settings or bookmarks run and green (list any that
  also fail on origin/main separately).
- Report lists the suites run and any test that was changed in behaviour, not
  just setup.
