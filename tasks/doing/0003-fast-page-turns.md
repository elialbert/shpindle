---
id: 0003
title: Fast page turns (instant by default)
owner: codex (coordinator t1b)
depends-on: PR #2 (fork setup)
branch: task/0003-fast-page-turns
---

# 0003 — Fast page turns (instant by default)

The owner's requirement: the page-turn animation must never slow reading.

## Wanted

1. Default: an instant page turn (no animation) for taps and swipes in paged
   EPUB. A very short slide is acceptable only if instant isn't possible for
   swipes.
2. A reader setting, **Page turn: Instant / Quick slide**, persisted like
   other reader preferences.
3. No added latency between the tap and the new page: check that nothing
   (debounce, progress saving, highlight re-render) runs synchronously before
   the turn.

## Done when

A unit test covers the preference and its default. In the simulator, page
turns are instant by default and the setting switches to the quick slide.
The report notes any latency found and fixed.
