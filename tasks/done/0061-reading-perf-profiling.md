---
id: 0061
title: Performance profiling epic, step 1: measure where reading is slow (simulator + phone)
owner: codex (coordinator t1b)
depends-on: 0058, 0060
branch: task/0061-reading-perf-profiling
---

# 0061 Reading performance profiling (epic kickoff)

Eli: "we want to know exactly where and why the most important page reading
operations (loading a book, turning the page, new chapter, etc) are slow."

This is a **measurement** task, not an optimisation task. The output is a
trustworthy breakdown of where the time goes, plus the instrumentation to keep
measuring. Fixes become follow-up tasks in the epic, ranked by what the numbers
show. Fix only trivial, obviously safe things you find along the way, and list
each one.

## Operations to measure

1. **Open a book**: cold app launch → book, and warm (library → book). Include reopening the
   same book and opening a different one.
2. **Page turn** within a chapter: swipe and tap, forward and back, and pages
   with highlights/ink.
3. **Chapter boundary turn** (next/previous chapter loads a new resource).
4. **Jump**: TOC entry, search result, highlight/bookmark, progress slider.
5. **Settings change** that re-lays out the page: font size, theme, rotation.
6. **Return from background**, including after WebContent has been killed.

For each one, split the time into phases. At least: input → our handler;
our Swift work (position, persistence, sync, ink); Readium navigator work,
including its fixed sleeps (0.2 s / 0.3 s found by 0058); WebKit (process
start, resource load, layout, JS evaluation, first paint); and main-thread
blocking. Say *why* each slow phase is slow: the code path and the cause.

## Instrumentation

- Build on `ReaderOpenTrace` (0058). Use `os_signpost` intervals with one
  consistent subsystem/category per operation, so Instruments (Points of
  Interest / os_signpost) and `log stream` both show them. Cost in Release must
  be negligible.
- **Phone logs:** Eli is not going to run Instruments. Add an on-device perf
  log he can share. Keep a ring buffer of the last ~200 operations with their
  phase timings. Add a "Copy performance log" action next to the existing
  "Copy Logs" (it must contain no book text or personal data, only timings,
  operation types, and book size/chapter counts). The log must be on in
  TestFlight/Release builds but cheap.
- Simulator measurements: a repeatable script or UI-test plan (e.g. a
  `Perf` test plan or `scripts/perf-run.sh`). It should run each operation N
  times on the fixture books plus one large real-world-sized EPUB fixture and
  print medians / p90s. Exclude automation overhead, as 0058 did, and say how.

## Deliverables

- `docs/perf/reading-profile.md`: a table per operation (median, p90, phase
  breakdown) on the simulator, method notes, and a ranked list of the top
  bottlenecks with root cause and proposed fix (size: S/M/L, risk), each
  ready to become a follow-up task. Flag anything that needs a Readium fork
  (Eli's call). Flag anything that is simulator-only (e.g. the QuickLook dlopen
  found in 0058).
- The phone perf log + copy action, and a short "how Eli captures a phone
  run" section in the doc (which operations to do, then tap Copy).
- The simulator perf script/plan.

## Constraints

- Don't change restore/open/turn behaviour beyond trivial fixes (0057, 0058,
  0060 own those paths). No phone install or TestFlight upload.
- Fast plan stays green. Don't add the perf plan to Fast.
- Never read ~/Downloads or ~/Projects.
