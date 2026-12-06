---
id: 0020
title: Easier-to-read defaults and a stepped font-size slider
owner: agy
depends-on: vreader 0007 merged (touches the same margin code)
spec: none
branch: task/0020-readability
---

# 0020 — Readability pass

Owner request (Eli, 2026-12-06), after comparing the phone side by side with
Kindle (Bookerly, same book, dark theme): Kindle "is easier to read" though
they look very similar. Measured differences (estimates from screenshots, 942 px
wide): Kindle text ~#CFCFCF on black vs ours ~#B4B4B4; Kindle x-height ~20 px
vs Literata ~18 px at the default size; side margins 5% vs our 6.4%; line
height ~1.5 in both (keep it). Our justified lines show wider word gaps.

All values below are owner-may-flip defaults: make them easy to find in code.

## Wanted

1. **Brighter text in the dark theme:** body text ~#D0D0D0 on black (was
   ~#B4B4B4). Check the other themes' body-text contrast too and raise any
   that are below ~12:1, without changing the background colours.
2. **Default font size one step larger** (~6%). Existing users' saved size is
   left alone.
3. **Side margins ~5% of the screen width** (from ~6.4%), keeping the 0007
   top/bottom margin readouts clear of the text and the Dynamic Island.
4. **Fewer rivers in justified text:** keep justify + hyphenation, and add a
   small negative word-spacing (about -0.02em) and/or hyphenation limits if
   Readium's CSS allows; compare before/after on a page with loose lines.
5. **Font-size chooser with visible stops:** the slider shows tick marks for
   each available size and snaps to them (with a light haptic per step), so
   picking a size doesn't "boop back and forth". Lower the maximum size: the
   current top end is bigger than needed. Pick a sensible set of ~8–10 steps,
   and say which in the report.

## Done when

- Tests updated or added for the new defaults and the stepped slider values.
- Simulator screenshots (dark theme, default size) before/after in the
  report, plus one of the font-size chooser.
- Full default test plan green.
