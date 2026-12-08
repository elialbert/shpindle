---
id: 0058
title: Instant book open - no blank delay before the saved page appears
owner: claude-sonnet (coordinator t1b)
depends-on: 0056
branch: task/0058-instant-book-open
---

# 0058 Instant book open

Owner (Eli, 2026-12-08), after testing #59 on the phone: "the 1 second delay is utterly unacceptable ... a reader
app is simple and does one thing well. please add a task to fix this bug correctly."

## Bug
Opening a book shows a blank or cover screen for about 1 s before the saved page appears. Earlier we accepted
this; it is no longer acceptable. The target is that the saved page is the first thing the reader sees, with no
perceptible blank, as in Apple Books or Kindle.

## Do it correctly (root cause, not a shorter timer)
1. Measure the open path with signposts, on the simulator and in a repeatable UI test, covering:
   - tap in the library;
   - reader VC created;
   - publication opened (Readium streamer/parse);
   - navigator created;
   - first content paint;
   - correct page visible;
   - cover removed.
   Record a table of medians and p90s.
2. Find where the time goes. Likely suspects (verify, don't assume):
   - opening at the start and then `go(to:)` to the saved locator, instead of passing the saved locator as the
     navigator's **initial location**;
   - the 0056 restore cover waiting for N stable location checks or settle timers;
   - the 0053 line-fit pass or a web-view resize forcing re-pagination after first paint;
   - publication parsing or position-list computation on the main thread, or repeated on every open (cache it);
   - synchronous DB or sync work before presenting;
   - decorations or ink applied before the page shows;
   - a deferred push/present animation.
3. Fix the causes, for example:
   - initial location at construction, so the first paint is the right page;
   - remove or shrink the cover only once the first paint is provably right, using an event rather than a timer;
   - cache or parallelise the parse and positions;
   - defer non-visual work until after first paint.
   Keep every 0056 guarantee: never save an unreached position, the right page after a restore, reflowable and FXL
   restores, rotation. Keep 0053 (no highlight flash) and 0049 (HUD tap).
4. Show the right page without any visible jump from the start to the saved page.

## Acceptance
- A before/after table: tap to correct page visible, median and p90, with the method. Target ≤ 250 ms on the
  simulator for a warm open, with no blank frame between the library and the page. Explain what remains if the
  target can't be met.
- A regression guard: a UI or ReaderRender test that fails if the open shows the wrong page first, or if
  open-to-correct-page exceeds a generous bound.
- The Fast and ReaderRender plans are green, along with the 0056 restore tests.
- The report lists what to check on the device (cold vs warm open, a large EPUB, PDF/FXL).
