---
id: 0242
title: Position telemetry: page + top words on close/open, and every page turn with its source
owner: claude (worker vreader-0242)
depends-on: []
branch: task/0242-position-trace
---

# 0242 Position telemetry for stray page turns

## Why
Eli (2026-12-20): "does shpindle phone telemetry give you page when app closed and page when app
open? or like, word at top of screen? if not let's add it. i'm beginning to think there's still a
page turned forward bug. hard to tell since it's so easy to hit the touchscreen without noticing"

Today the diagnostics upload has: ReadingSessions close lines with progression only (e.g.
"progression 0.855054 -> 0.857103"), nothing about where the reader lands on open/foreground,
and perf events per turn (tapForward, swipeForward, chapterTapForward…) with timings but no
from/to position and no touch location. So a stray forward turn can't be told apart from a
real one, and a "reopened one page ahead" bug can't be seen.

## Do
Add `[NOTICE]` log lines in a new `PositionTrace` category (they flow through the existing
diagnostics upload; Eli's own self-hosted server, so short book text is fine):
1. **Snapshot** lines with: event, short book id, chapter href, chapter progression,
   totalProgression, position index / total if known, and the first ~8 words of text at the top
   of the visible page (from the web view; for PDF the page number instead of words). Emit on:
   - app background / will-terminate / reader close (the position actually saved),
   - app foreground and book open/restore, once the page is revealed (where the reader landed),
   - sync adoption that moves the reader (from → to).
2. **Turn** lines, one per page/chapter turn: source (tap zone left/right + the touch x,y as a
   fraction of the screen, swipe with direction/velocity, edge/chapter tap, selection-drag
   paging from 0239, keyboard/hardware, VoiceOver, programmatic: restore/sync/TOC/search/link),
   from and to (progression + top words), and app state (active/inactive). Any turn whose source
   can't be named logs `source=unknown` with a short stack tag. Those are the lines we're after.
3. Keep it cheap: reading the top words must not slow page turns (do it after the turn settles,
   off the hot path; skip it if the JS call takes >50 ms). Don't log on every scroll frame.
4. Logs only; no behaviour change.

## Done when
- A unit/UI test shows a tap turn, a swipe turn and a background → foreground cycle produce the
  expected PositionTrace lines (with top words) in the diagnostics buffer.
- Fast plan passes; no page-turn perf regression in the swipe/tap perf tests.
- The report lists the exact line formats so the coordinator can query them.
