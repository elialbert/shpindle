# 0213 page-turn 15% faster

Owner: claude (sonnet). Size: tiny.

Eli (2026-12-13): "make the page turn animation 15% faster".
`PageTurnAnimator.duration` 0.1105 s -> 0.094 s (0.1105 x 0.85). It is the single
constant used by EPUB and PDF, tap and swipe turns. Update the hard-coded test.
Interactive swipes must keep tracking the finger.
