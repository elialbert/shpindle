---
id: "0215"
title: Low light — text 10% brighter at every screen brightness
owner: claude (worker vreader-0215)
depends-on: ""
branch: task/0215-low-light-brighter-default
difficulty: Sonnet (small curve change + tests)
---
# 0215: low light — make the default 10% brighter

## Why
Eli (12-13): "bring the default brightness level in the app (at any OS brightness, the relative in-app brightness) up 10%. When I slide phone brightness all the way down, the in-app text should be slightly more readable. Then when my eyes adjust, I'll drag the slider down lower."

Today `LowLight.factor` runs from 1.0 at full screen brightness to ~0.444 at minimum (EPUB text shade #cfcfcf → #5c5c5c, `Shpindle/Models/LowLight.swift`). The user's EPUB text brightness slider (`epubTextBrightnessOffset`, default 0, `ReaderSettingsStore`, clamped by `ReaderThemeV2.clampedEPUBTextBrightnessOffset`) adjusts on top.

## Do
1. Raise the default low-light result by about 10% (relative) wherever the curve dims, so at minimum screen brightness the text is ~10% brighter than today (shade ~92 → ~101; factor ~0.444 → ~0.49). Full brightness stays unchanged. Keep the eased curve shape. Everything derived from `factor` (text, links, images, chrome/PDF/library overlay) follows automatically; check that it does.
2. **The slider must still reach at least as dark as today's minimum**, so Eli can drag below the new default once his eyes adjust. Widen the slider's lower clamp if needed.
3. **Eli's own saved value:** if he has a stored non-zero offset (it is synced via prefs), the new default must not leave him with no visible change or push him past the clamp. Change the baseline (curve), not the stored offset, and don't migrate stored values. Say in the report what an existing saved offset now produces.
4. Update the unit tests for the curve and clamp values; add one for "slider reaches today's minimum".

## Done when
- [ ] At minimum brightness with offset 0, the text shade is ~10% brighter than before; full brightness unchanged.
- [ ] The slider can still go at least as dark as the old minimum.
- [ ] Unit tests updated/added; Fast green; ReaderRender gate green.
- [ ] Report states the old and new shades at brightness 0 / 0.25 / 0.5 and the new slider range.
