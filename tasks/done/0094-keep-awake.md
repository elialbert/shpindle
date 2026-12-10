---
id: 0094
title: Keep the screen awake while reading (configurable)
owner: claude-sonnet (worker vreader-0094)
depends-on: none
branch: task/0094-keep-awake
---

# 0094 — Keep the screen awake while reading

Requested by Sara via Eli (2026-12-09): "screen should keep awake unlocked while reading. make it configurable".

## Behaviour
- New Reading setting "Keep screen awake": **Off / 10 min / 30 min / Always**. Default **30 min** (coordinator default, owner may flip): the screen stays awake while a book is open and the user interacted (page turn, scroll, tap, TTS playing) within the last N minutes; after that the normal auto-lock applies again until the next interaction.
- Only while the reader is on screen and the app is active. Leaving the reader, backgrounding, or closing the book restores `UIApplication.shared.isIdleTimerDisabled = false` immediately.
- Works for EPUB and PDF (and any other reader surface in the app).
- Store the setting with the other reading preferences (it should be picked up by the future prefs-sync work; no server change now).

## Acceptance
- Unit tests for the policy (pure logic, injectable clock): Off never disables; Always disables while reading; 10/30 min re-enable the idle timer after the window and disable again on the next interaction; leaving the reader / backgrounding always re-enables.
- Settings UI shows the option with the default selected on a fresh install.
- Fast test plan passes. Report notes where interactions are hooked.
