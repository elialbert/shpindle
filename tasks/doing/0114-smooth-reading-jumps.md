---
id: 0114
title: Smooth reading — link-history races + scrubber stutter
owner: claude-opus-5-5 (worker vreader-0114)
depends-on:
branch: task/0114-smooth-reading-jumps
---

# 0114 — Smooth reading: link history + scrubber follow-ups

Eli's priority is bug fixes and smooth reading. These are review leftovers (#13 P3s, slider notes) in the reader's jump paths. Treat this as a hard task: there are timing races.

## Wanted
1. **Link history** (Back/Forward pills after tapping an internal link):
   - a link tapped while a jump is still in flight is dropped. Queue it or supersede the old jump; the last tap wins;
   - the Back origin is read after the async locate, so a page turn in that window records the wrong origin. Capture the origin synchronously at tap time;
   - `move` can push a no-op Back entry (same locator). Skip it;
   - pills flicker to disabled during jumps. Keep their state stable until the jump settles;
   - check whether `@preconcurrency import ReadiumShared` in ReadiumReaderCoordinator is still needed.
2. **Scrubber/slider:**
   - drag ticks re-render the reader body. Measure with the perf log or Instruments, then stop body re-renders during the drag (preview label only) and jump once on release or debounced;
   - a superseded jump's late callback can end a newer jump's hold. Tag holds with a jump id.
3. **Global reading speed** (0108 P3): it is re-blended on every counted turn. Blend once per book session (or weight correctly) so one book can't swamp it. Keep the existing time-left behaviour otherwise.

## Gates
- Fast plan + `--plan ReaderRender` pass.
- New tests cover:
  - overlapping link jumps (last wins);
  - origin captured before an async locate;
  - no no-op Back entry;
  - stale jump callback doesn't end a newer hold;
  - slider drag doesn't re-render the body (count renders or use a perf signpost);
  - reading-speed blending.
- Perf numbers before/after for a scrubber drag (from the perf log). EPUB and PDF both checked in the sim.

## Report
Usual `.task-report.md`, plus a perf before/after table and phone-check steps for Eli.
