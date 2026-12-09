---
id: 0079
title: Highlight menu can't be brought back after dismissing it
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: none
branch: task/0079-highlight-menu-reopen
---

# 0079 Bug: highlight menu can't be reopened after dismissal

Reported by Eli on the phone, 2026-12-09: "if i highlight some text and then dismiss the highlight
menu, i cant get it back."

## Repro (assumed EPUB/Readium; also check PDF and TXT)
1. Select text, choose highlight (or select text so the highlight/edit menu appears).
2. Dismiss the menu (tap elsewhere / swipe it away / tap the page).
3. Expected: tapping the existing highlight (or re-selecting the text) shows the highlight
   menu again (color, note, delete, copy). Actual: the menu never comes back.

## Work
- Reproduce in the sim first (UI test). Find the root cause: likely a stale "menu shown"
  state, a selection that never clears, or a tap-on-highlight handler that is not wired up
  or is swallowed by the page/chrome tap gesture or the ink overlay.
- Fix it so that (a) tapping an existing highlight always opens its menu, and (b) a new
  selection after dismissal shows the menu again. Same in PDF and TXT if they share the bug.
- Do not regress the tap-to-toggle-chrome or page-turn taps.

## Tests
A UI test covering highlight → dismiss → tap the highlight → menu visible, and select again →
menu visible. Plus a unit test for any state machine you change.
