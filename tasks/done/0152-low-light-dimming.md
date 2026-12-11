---
id: 0152
title: Low-light dimming everywhere: links, images, covers and chrome follow screen brightness
owner: claude-opus (worker vreader-0152)
depends-on: 0146 (#153, snapshot brightness key)
branch: task/0152-low-light-dimming
---

## Goal
Eli (2026-12-11): "when brightness is low, other stuff in the book and the app
needs to be low as well. imagine sensitive eyes at night. so, links are too
bright rn. some spots in the library. images."
Today only EPUB body text dims with screen brightness
(`ReaderThemeV2.epubTextColor(screenBrightness:offset:)`, Dark theme only).
Everything else keeps full intensity and stands out at night.

## Scope
1. **One shared rule.** Add a pure, unit-tested low-light function (brightness in,
   dim factor out) that follows the same curve as the body text: no change at full
   brightness, roughly 0.45 at minimum, monotonic, clamped, safe on non-finite
   input. Derive every item below from it; no per-view magic numbers. Dark theme
   only (as for text); Paper, Sepia and Photo are unchanged. Owner may flip.
2. **EPUB links.** Links (including visited and footnote links) never look brighter
   than the body text around them, at any brightness. They stay recognisable as links.
   Text brightness offset applies to them too.
3. **EPUB images.** `img`, `svg` and cover pages dim with the factor, including
   figures on white backgrounds. Other publisher-coloured content that still glares
   (tables, boxes, coloured text): dim it if cheap, otherwise list it in the report.
4. **PDF pages** in Dark theme dim by the same rule (a page is the biggest bright
   area in the app). Highlights and ink stay legible.
5. **Reader chrome** in Dark theme: bars, progress bar, accents, icons, popovers,
   settings sheet, and the edge-brightness bar itself.
6. **Library and Settings** when the app is in its dark appearance: book covers,
   Continue reading rail, title and subtitle, pill buttons, progress, accents and
   badges, the Shpindex library sheet. Audit every library state and list the bright
   spots found, with before/after values.
7. Everything updates live on `UIScreen.brightnessDidChangeNotification`, during the
   edge gesture, and on return to foreground.

## Constraints
- A brightness change must not reload, re-paginate or move the page, and must not
  flash. Prefer CSS variables and cheap opacity over per-image filters.
- No slowdown on the reader open path or page turns; library scrolling stays smooth.
- The open snapshot (0146) must not show an undimmed picture before the live page.
- Do not change screen brightness itself, or the edge gesture's gain (0151).
- Error and destructive colours stay distinguishable. Text stays readable at minimum.

## Gates
- Unit tests for the rule (ends, monotonic, non-finite) and for link <= body text luminance across the range.
- A test that a brightness change updates link and image styling without a reload or location change.
- Fast and ReaderRender plans green via guirun buildq.
- Screenshots saved outside the repo at brightness 0, 0.3 and 1.0 (the simulator
  ignores real brightness; use a DEBUG override): EPUB page with links, EPUB page
  with an image, PDF page, reader chrome, settings sheet, library grid, library list.

## Phone check
In a dark room with the Dark theme, slide brightness to minimum: no link, image,
cover or button stands out from the text. Slide back up: everything recovers.
