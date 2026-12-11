---
id: 0151
title: Tweaks from Eli QA: faster edge-brightness gesture, read-aloud speed up to 3x
owner: claude-sonnet (worker vreader-0151)
depends-on:
branch: task/0151-qa-tweaks-brightness-tts
---

## Goal
Two small feature tweaks Eli asked for after phone QA (2026-12-11).

## Scope
1. **Edge brightness gesture (0134, #141) is too sensitive / too slow.** Eli:
   "the right hand brightness control should adjust faster / less sensitively;
   i cant do the whole gamut before my finger runs out of screen." Increase the
   gain so the full range 0→100% fits comfortably within roughly a third to half
   of the screen height of vertical travel (choose a constant, document it, and
   make it relative to the view height so it works on every device size).
   Clamp at both ends; once clamped, reversing direction must respond at once
   (no dead zone). Keep the hold-to-activate behaviour unchanged.
2. **Read-aloud speed slider should go up to 3x.** Raise the maximum rate in
   Settings › Reading › Read aloud (and any in-reader speed control) to 3.0x.
   Check how the displayed multiplier maps to `AVSpeechUtterance.rate`
   (`AVSpeechUtteranceMaximumSpeechRate` is 1.0); if 3x cannot be expressed by
   the current mapping, adjust the mapping so 1x stays the same as today and
   3x reaches the maximum usable rate. Synced rate values (0119) must accept the
   new range; older clients must not crash on a value above their old maximum
   (clamp on read).
3. **Brightness persists (scope addition from Eli, 2026-12-11).** Eli: "dimming
   should change the settings, even from sidebar. setting should persist as
   before". The right-edge gesture sets the real screen brightness and that level
   stays: remove the 0134 restore behaviour (no putting the old brightness back on
   leaving the reader, switching book, going to the library or backgrounding).
   Delete `EdgeBrightnessRestore`, its calls/observers and tests; don't store or
   re-apply a level (a later Control Center / iOS change wins). Test: level set by
   the gesture is still in force after leaving the reader and on reopening a book.

## Gates
- Unit tests for the gain/clamp math and the rate mapping (1x unchanged, 3x valid, out-of-range clamped).
- Fast plan green via guirun buildq.
- No change to reader open path or HUD layout.

## Phone check
Hold the right edge, slide: the full brightness range fits in one comfortable stroke. Read aloud at 3x works and the setting survives relaunch.
