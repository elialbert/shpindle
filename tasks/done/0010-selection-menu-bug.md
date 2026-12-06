---
id: 0010
title: Text selection menu: highlight and note actions do nothing
owner: claude (coordinator t1b)
depends-on: PR #2 (fork setup)
branch: task/0010-selection-menu-bug
---

# 0010 — Text selection menu: highlight and note actions do nothing

Bug report from the owner's iPhone (2026-12-05), paged EPUB on Readium.

## Problem

Select text, then tap a highlight color in the menu that appears: nothing
happens. Nothing in that menu works (highlight, note, other actions). It
looks as if the menu is dismissed by the tap landing behind it (the
reader's tap-to-toggle-toolbars or page-turn gesture) before the menu
action fires.

## Investigate

- Gesture conflict: the reader's tap recognizer vs the selection menu.
  Tap-to-toggle should not fire while a selection or menu is active.
- Whether this is a fork-only regression: compare upstream's latest
  release tag with the `main` we forked, and check upstream issues for it.
- Readium's `EditingAction` / selection callback wiring.

## Done when

A regression test reproduces it if feasible. In the simulator: select text →
choose a highlight color → the highlight appears and persists after reopening
the book. Adding a note works too. The report states the root cause.
