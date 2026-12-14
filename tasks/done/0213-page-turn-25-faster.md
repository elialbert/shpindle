# 0213 page-turn 25% faster

Owner: claude (sonnet). Size: tiny.

Eli (2026-12-13): page turn 25% faster (revised from 15%).
`PageTurnAnimator.duration` 0.1105 s -> 0.083 s (0.1105 x 0.75). It is the single
constant used by EPUB and PDF, tap and swipe turns. Update the hard-coded test.
Interactive swipes must keep tracking the finger.
