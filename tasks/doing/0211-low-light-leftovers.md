---
id: "0211"
title: Low-light leftovers (selection handles, tint, nested SVG)
owner: claude (coordinator t1b)
depends-on: ""
branch: task/0211-low-light-leftovers
difficulty: Sonnet (CSS/JS in the EPUB injection; render tests)
---
# 0211: finish low-light dimming in EPUB (0157 / #165 follow-ups)

## Why
Visible at night: with low light on, the text selection tint and selection handles stay bright orange, and a text-free `svg` nested inside a `foreignObject` that contains another `foreignObject` can be dimmed twice (0157 P2s, NOTES). Also the R3 line fix uses an 8000-unit SVG filter region; SVGs over ~4000 units are untested.

## Do
1. Dim the selection highlight (`::selection`) to match the low-light level; check what the native handles can be tinted (UITextInput selection tint / `tintColor` on the web view) and tone them down with the same level, without hiding them.
2. Make the dim filter idempotent for nested foreignObject/SVG (apply once at the outermost, or mark processed nodes), with a render test fixture.
3. Test an SVG larger than 4000 units (cover page style) for clipping/colour; fix or document the bound.
4. Do NOT touch the PDF brightness-0 question (product call, still open).

## Done when
- [ ] Selection tint and handles visibly dimmer in low light, normal in normal mode (ReaderRender frame test or screenshot-verified by a subagent).
- [ ] Nested SVG fixture dims exactly once; big SVG fixture renders without clipping.
- [ ] Fast + ReaderRender green.
