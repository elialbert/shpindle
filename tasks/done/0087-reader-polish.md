---
id: 0087
title: Small reader polish leftovers
owner: claude (worker vreader-0087)
depends-on: none
branch: task/0087-reader-polish
---

# 0087 Small reader polish from review leftovers

1. The line-spacing preview lags about 250 ms after a drag pauses; font size updates live.
   Make spacing live too (ReaderSettingsPanel.swift ~728), or debounce it to within one frame.
2. While loading, the empty trailing metrics button is still a VoiceOver element and a tap
   target (0080 P3). Hide it while it's empty.
3. On fixed-layout two-page spreads, the reported href is the left page's, so a jump to
   the right page waits the full 2 s hold (#80 P3). Match either page of the spread.
4. Flaky tests: testFontSizeSliderExists / AccessibilityLabel scroll lookup;
   testReaderSettingsAudit hitRegion "Text Brightness". Make them reliable.

## Tests
A unit/UI test for each fix; the flaky tests pass 3/3.
