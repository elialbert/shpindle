---
id: "0212"
title: Remove the rotation cover glue by fixing the spread reload
owner: claude (coordinator t1b)
depends-on: "0206"
branch: task/0212-rotation-reload-no-cover
difficulty: Opus (Readium internals, rendering race)
---
# 0212: rotation shows one wrong frame while Readium reloads the spread

## Why
0173 (#184) kept "the rotation cover" glue because removing it made ReaderRender's rotate-back frames flaky: one frame of page 1 shows while Readium reloads the spread after a rotation. The cover hides this at the cost of extra code and a visible blank/hold on rotate. Readium is vendored (0175), so the fix belongs in the spread reload (PaginationView/EPUBSpreadView), not in app glue. Same files as 0206 (page-turn latency), so start after 0206 merges.

## Do
1. Reproduce with the ReaderRender rotate-back test without the cover; capture the bad frame (log, not just a screenshot).
2. Keep the old snapshot/spread visible until the reloaded spread has laid out at the restored anchor (0173 content anchor), then swap. Bound it with a timeout fallback like the existing reveal.
3. Delete the cover glue once the frames are stable; repeat the rotate tests 10x for flakiness.
4. Report rotate latency before/after on the sim (and phone numbers if the diagnostics upload has any).

## Done when
- [ ] No cover code; rotate and rotate-back keep the same place, no wrong frame in 10 consecutive ReaderRender runs.
- [ ] Rotate-to-settled time not worse than before.
- [ ] Fast + ReaderRender + ReaderIntegration green.
