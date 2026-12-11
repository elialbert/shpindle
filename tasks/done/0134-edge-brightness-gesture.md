---
id: 0134
title: Brightness gesture — long-press then slide on the right edge of the page
owner: claude-sonnet (worker vreader-0134)
depends-on:
branch: task/0134-edge-brightness-gesture
---

# 0134 — Edge brightness gesture (feature; spare capacity)

Eli, 2026-12-10: the Display brightness control "should be also editable, movable by sort of moving your right thumb up and down on the right side of the book itself… a little bit tricky to get it right so that you don't accidentally activate it… you have to hold for a second, then start scrolling up or down, rather than just a quick brush… when you activate it, it could… do a little haptic, and then it could show you a vertical scroll bar. So it's obvious that that's what you're doing."

## Required
1. **Zone:** a strip along the right edge of the reading area, about 44pt wide or ~12% of the width, whichever is wider, inside the safe area. It covers EPUB and PDF.
2. **Activation:** a long press of about 0.5–1.0s, kept as a tunable constant (start at 0.6s) with little movement (under about 10pt). Then a vertical drag changes brightness. A quick swipe, a tap or a page-turn swipe must keep working exactly as before. The gesture must not fire during a text selection, a link tap or a scroll, and must not conflict with Readium's own gestures or with long-press text selection. Resolve the conflict explicitly, e.g. the edge long-press wins only in the zone.
3. **Feedback:** a haptic on activation (UIImpactFeedbackGenerator, light or medium). A vertical brightness bar shows near the edge while dragging, with a sun icon and the current level, and fades out about 1s after release.
4. **Same value as the Display brightness control:** it uses the same setting and storage, so Display shows the new value and it persists the same way. Up means brighter; the full range is roughly one screen-height swipe.
5. **Setting:** Settings › Reading › "Brightness gesture" toggle, default on (owner-may-flip). VoiceOver: there's no gesture under VoiceOver; the Display control is the accessible path.

## Tests
- Unit: the mapping from drag delta to brightness is clamped; there's no activation below the hold threshold, or with movement before it.
- UI test, if feasible: a long press plus drag on the right edge changes the Display brightness value, and a quick swipe there still turns the page.

## Phone check
Hold your right thumb on the right edge for about half a second: you feel a buzz, a bar appears, and sliding up or down changes brightness. Quick swipes and taps still turn pages and select text normally.
