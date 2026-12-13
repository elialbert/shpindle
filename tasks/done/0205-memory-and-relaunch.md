---
id: "0205"
title: Memory footprint + fast, correct relaunch after iOS kills the app
owner: claude (worker vreader-0205, mini)
depends-on:
branch: task/0205-memory-and-relaunch
difficulty: Opus (memory/perf, lifecycle, cross-module)
---
# 0205: keep memory low, and make the relaunch after a jetsam kill fast and bug-free

## Why
Eli (2026-12-13): "one of the biggest impacts to ios app perf is memory usage bc the
ios app reaper is very aggressive. so when an app gets reaped it has to hard reload
which is always slow and or buggy. … make sure hard reloading is fast and bug free,
and make sure our memory usage is commensurate with the tasks we're doing and no
higher."

## Part A: memory
1. Measure resident/footprint memory (`phys_footprint` via `task_info`, plus Instruments
   Allocations/VM Tracker in the sim; on the phone via the diagnostics perf upload if
   enabled) for: launch to library; open an EPUB; read ~50 page turns; open a PDF; go back
   to the library; background the app. Record a table in the report.
2. Find what holds more than the current screen needs. Likely suspects: the prewarmed
   EPUB web-view pool (0185/0195), spread preload (0178), Readium positions/page maps and
   publication objects kept after close, PDF page caches/thumbnails, cover image caches,
   diagnostics/log buffers, retain cycles leaking a closed reader (check that the reader,
   navigator, WKWebViews and publication deallocate on close: add a leak test).
3. Fix: release on close and on background, respond to `didReceiveMemoryWarning` /
   `UIApplication.didReceiveMemoryWarningNotification` (drain pools and caches), bound
   caches by size, and drop the web-view pool when backgrounded (check 0195 already does
   this). Each fix keeps open/turn speed (perf-run: no regression beyond noise; note any
   trade-off with numbers).
4. Add a DEBUG/diagnostics memory mark (footprint at open, after N turns, at background)
   so device numbers arrive via diagnostics without Eli relaying anything.

## Part B: relaunch after a kill
1. Reproduce a jetsam-style kill: background the app mid-book, kill it (sim: `xcrun simctl
   terminate` / SIGKILL; no clean shutdown), relaunch. Also kill during a page turn, with a
   pending position/bookmark/note write, and during sync.
2. Expected (owner-may-flip): relaunch returns to the same book at the same place, with the
   reader shown straight away (no library flash), no lost position/highlight/note/session,
   no duplicate ops, no stuck spinner. Measure time from launch to first rendered page and
   compare with a normal cold open; make it no slower than a normal open of that book
   (state restoration persisted on background, prewarm started early).
3. Make sure state needed for this is written on `sceneDidEnterBackground` / when it
   changes (not only on clean exit), and that restoring tolerates a half-written or stale
   file.
4. Tests: a relaunch-restoration test (unit/integration) for each kill point above, and a
   sim UI test that kills and relaunches mid-book and checks the place.

## Acceptance
- [ ] Memory table before/after in the report; the closed reader deallocates (leak test).
- [ ] Memory-warning handler drains caches/pools (test).
- [ ] Kill-and-relaunch returns to the same place, shown directly, with nothing lost; time
      to first page reported and no slower than a normal open.
- [ ] Fast + ReaderIntegration + ReaderRender green; perf-run shows no regression.
- [ ] If the work is too big for one PR, land Part B first (correctness), then file Part A
      remainder as a follow-up with the measurements so far.
