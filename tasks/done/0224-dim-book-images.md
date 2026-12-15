---
id: 0224
title: Book images (section-break ornaments) stay too bright with brightness down
owner: claude (worker vreader-0224)
depends-on: none
branch: task/0224-dim-book-images
---

# 0224 Dim book images in dark / low-brightness reading

## Why (Eli, 2026-12-14, with a phone screenshot)
"this chapter divider is too bright with brightness turned down". In The Broken Earth (dark
theme, in-app brightness turned down) a section-break ornament (a small inline image: a light-grey
bar with three dark asterisk glyphs, ~290x24 px on screen) shows at near full brightness while the
body text around it is dimmed to mid grey. So the text dims but the book's images do not.

## Start reading
How the reader applies the in-app brightness / dark theme to EPUB content (the CSS/user
settings injected into the Readium spread, and any brightness overlay), and how `img`/`svg`
content is styled in dark themes.

## Work (conservative defaults, owner-may-flip; note them in the report)
- Images in the book (img, svg image, CSS background images if practical) follow the same
  dimming as the text: when brightness is turned down, they dim by the same factor.
- In dark themes, small decorative images (ornaments, dividers: e.g. both sides under ~a third of
  the column width, or height under ~3 lines) also get blended to the dark background (e.g.
  invert + hue-rotate, or a reduced-opacity treatment) so a light box doesn't glow. Photos/large
  illustrations and covers are only dimmed, never inverted.
- Light theme at full brightness: unchanged.
- Must not cost page-turn or open time; follow the existing render path, no per-image JS loops on
  every turn if CSS can do it. ReaderRender tests must stay green.

## Tests
- Unit/render tests for the CSS/settings produced per theme and brightness level.
- A render test or snapshot with an EPUB fixture holding a small ornament image and a large image,
  in dark theme at low brightness: ornament blended/dimmed, large image dimmed only.
- Screenshots (outside repo): dark + low brightness before/after; light theme unchanged.

## Done when
Tests green; phone check: The Broken Earth section break in dark theme with brightness down no
longer stands out brighter than the text.
