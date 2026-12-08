---
id: 0063
title: Faster book open (pre-document delay + Readium spread sleeps)
owner:
depends-on: 0058, 0061
branch: task/0063-book-open-speed
---

# 0063 Faster book open

Eli (2026-12-08), on the phone: "all looking great except book opening is still
almost 2 seconds. the profiling should help there".

0061 profiled open (see `tasks/done/0061-reading-perf-profiling.md` and the
`ReaderPerformance` trace; Settings → About → Copy performance log). On the
simulator, library tap → page is ~3 s and almost all of it is
**navigator → first location** (~2.7–3.5 s; "probe start → first JS" and
"script wait" ≈ the same). Saved-position read, spine parse, publication open
and navigator setup are each under ~100 ms. Ranked follow-ups 1–3 from 0061 are
this task.

## What to do

1. **Split the pre-document delay.** Add trace marks (reuse `ReaderPerformance`)
   that separate positions computation, WebContent process startup / first
   navigation, resource serving, and Readium's own spread-load waits. Report a
   table (sim; medians of ≥3) before changing anything.
2. **Remove the biggest avoidable chunk(s)**, in order of payoff vs risk:
   - Positions: if Readium computes positions (or the publication) on every
     open, reuse/cache them safely per book (invalidate on file change), or
     make them lazy so they are off the open's critical path.
   - Readium's fixed spread-load sleeps (`EPUBSpreadView` / navigator, the
     ~0.2 s + 0.3 s delays noted in 0058): replace them with a readiness signal
     if that can be done with a small, well-contained patch to our Readium
     dependency (say how the patch is carried). If it needs a big fork, stop
     and report the options instead.
   - WebContent warm-up: e.g. pre-warming a web view / process pool while the
     library is shown, if the data says startup dominates.
   - App-side proof of the saved page (0061 follow-up 3) only if it is still a
     visible share after the above.
3. Re-measure with the same method and report before/after.

## Must not regress

- **Render correctness is non-negotiable:** the cover stays until the saved
  page and its ink are both on screen (ReaderRender plan, especially
  `ReaderRenderFrameTests` and `ReadiumEPUBReopenPageTests`). #67 just fixed a
  regression where the cover lifted before Readium's `showSpread()`; don't
  reintroduce it.
- Correct restore position (no wrong page flashing), fixed-layout books,
  rotation and font-size restore.
- Page-turn smoothness.

## Done when

- Open time (library tap → saved page visible) is measurably shorter on the
  sim, with the before/after table in the report; target ≤ ~1 s warm on the
  sim, but report honestly if not reachable without a large Readium fork.
- Fast and ReaderRender plans green.
