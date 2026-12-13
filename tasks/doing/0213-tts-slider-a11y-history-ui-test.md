---
id: "0213"
title: Read-aloud speed slider VoiceOver value + history swipe-delete UI test
owner: claude (coordinator t1b)
depends-on: ""
branch: task/0213-tts-slider-a11y-history-ui-test
difficulty: Sonnet (small SwiftUI a11y + one UI test)
---
# 0213: read-aloud speed slider a11y value, swipe-to-delete UI test

## Why
The read-aloud speed sliders (TTSControlBar.swift `ttsSpeedSlider`, TTSVoicePickerView.swift `ttsSettingsSpeedSlider`) have no `accessibilityValue`, so VoiceOver reads a raw percentage and the read-aloud UI smoke (0158) parses `slider.value` as a raw Double (NOTES #164). Swipe-to-delete on history rows is unit-tested only (NOTES #167).

## Do
1. Add an `accessibilityValue` to both speed sliders in a human form (e.g. "1.2x"), using the same formatting as the visible speed label; keep `accessibilityLabel`.
2. Update the 0158 smoke test to read the new value format instead of parsing a raw Double.
3. Add a UI test that swipes a history row to delete it and checks it is gone (and the book remains).

## Done when
- [ ] VoiceOver value on both sliders matches the visible speed label; adjustable still works.
- [ ] Read-aloud smoke and new swipe-delete UI test pass.
- [ ] Fast + the touched UI classes green.
