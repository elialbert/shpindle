---
id: 0042
title: Full-height reading page; reader HUD overlays the text
owner: claude (coordinator t1b)
depends-on: 0006 (#43), 0006b (#44)
branch: task/0042-full-height-page
---

# 0042 — Full-height page, HUD overlays the text

Eli 2026-12-07, after 0006b reached his phone: "it doesnt look longer. id
much rather have the bottom extend to the bottom and then get covered by the
hud when i click".

## Background
0006 (#43) required "text never sits under the toolbars" and "showing/hiding
the toolbars doesn't re-paginate", so it permanently reserved the top and
bottom bar areas, even with the bars hidden. 0006b (#44) slimmed the bars, but
the page is still short. Eli now prefers the Kindle model.

## Wanted
1. With the HUD hidden, the text uses the full screen height. Only the safe
   area and a normal reading margin (top and bottom) are left: no reserved bar
   rows. That applies to the Readium EPUB reader and to PDF.
2. Tapping shows the HUD (top bar, bottom scrubber/toolbar, link-history
   pills) **on top of** the text. It covers the text and must not reflow,
   re-paginate or shift it. Hiding it reveals the same text in the same place.
3. Keep the opaque bar backgrounds from #43, so covered text doesn't show
   through. Keep the slim bars from #44.
4. Ink: the ink content box must still match the text box exactly. It no longer
   depends on the HUD, so the shared bottom-inset helper from #44 may simplify.
5. Update or replace the 0006/0006b UI geometry tests (Task0015 link history,
   Task0022 overlay, chrome toggle tests). The new invariant: the text frame is
   identical with the HUD shown and hidden, and the hidden-HUD text frame
   reaches within a normal margin of the safe-area bottom.

## Done when
- Build passes and Fast is green (list failures that also fail on origin/main).
- Simulator screenshots (portrait; landscape if the sim cooperates) with the
  HUD hidden and shown. Report the text-area height before/after vs origin/main.
