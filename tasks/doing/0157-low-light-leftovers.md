---
id: 0157
title: Dim highlights, ink and selection popovers in low light
owner: claude-sonnet (worker, vreader-0157)
depends-on: 0152
branch: task/0157-low-light-leftovers
---

Follow-up from task 0152 (low-light dimming). Owner's request: when brightness is low, everything in the book and the app should be low too, for sensitive eyes at night. Sonnet.

## Problem

In the Dark theme, these do not follow the shared low-light factor (`LowLight.factor` in `vreader/Models/LowLight.swift`):

- EPUB highlight decorations (Readium tinted washes).
- EPUB ink strokes (the navigator's ink layer).
- The highlight-action popover and the text-selection popover (presented by UIKit).
- Text inside an inline `<svg>` gets both the text colour and the image opacity, so it is dimmer than the body text.

The status bar, system alerts, share sheet and keyboard cannot be dimmed by the app and are out of scope.

## Wanted

- Highlights, ink and both popovers use the same factor and the same theme gate (`ReaderThemeV2.supportsLowLight`), with no per-view numbers.
- Highlight colours stay distinguishable from each other at brightness 0, and the text on them stays readable.
- Dimming is display only: stored and synced highlight and ink colours never change.
- Changes are live while brightness moves, with no reload, page move or flash. Drawing ink has no added lag.
- PDF is already dimmed by an overlay; do not dim its highlights or ink twice.
- Inline `<svg>` text matches the body text, if that is possible without undoing the image dimming.

## Tests

- Unit: displayed highlight and ink colours across the brightness range; stored colours unchanged; other themes unchanged.
- ReaderRender: a brightness change restyles an existing highlight without a reload or page move.
- Screenshots at brightness 0, 0.3 and 1.0: a page with every highlight colour, a page with ink, both popovers.
- Fast and ReaderRender through `guirun buildq`.
- Say in the report what still needs checking on the phone (Pencil drawing in particular).
