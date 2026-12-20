---
id: 0239
title: Page-turning while dragging a selection — delay, deeper margin zone, snap back and stay
owner: claude (worker vreader-0239)
depends-on: []
branch: task/0239-selection-drag-paging
---

# 0239 Page-turning while dragging a selection

## Why
Eli (2026-12-20): "when i start a highlight on a leftmost word the book immediately starts
paging left. that's a bad ux. im thinking adding a short delay to the paging while
highlighting will help, and also moving the trigger zone farther into the margins.
then, once it's doing its weird 'slide the page' style paging while highlighting, say i
don't want that and i drag my finger back the other way- it currently doesn't snap back,
just starts sliding forward to next page. in that situation, once it slides into the
current page, it needs to be stuck there until reactivated again on a margin."

## Find first
Locate what drives the turn today. The coordinator found no app code that turns pages during
a selection drag, so it is most likely WebKit's own selection autoscroll moving the paginated
EPUB WKWebView scroll view (the "slide" look is a partial contentOffset change, not a Readium
page turn). Confirm (EPUB reflowable first; check PDF and fixed-layout and say whether they
show the same problem). If it is WebKit's autoscroll, the fix has to take control of the
scroll view while a selection drag is active (e.g. clamp contentOffset to the current page
and drive the turn ourselves), since WebKit exposes no knob for it.

## Wanted behaviour (selection/handle drag only; normal swipes and taps unchanged)
1. **Dead zone near the edge of the text:** starting or extending a selection on the first or
   last word of a line never moves the page. The trigger zone is the outer margin only
   (pick a width, e.g. the outer ~half of the page margin / ≤ ~24 pt from the screen edge;
   record it as owner-may-flip).
2. **Delay:** the finger must stay in the trigger zone for a short dwell (~0.5 s,
   owner-may-flip) before any paging starts.
3. **Whole-page snap, not slide:** prefer turning one full page per dwell (and repeating
   after another dwell if the finger stays) over a continuous slide. If a continuous slide is
   kept, it must always settle on a page boundary.
4. **Back out = snap back and lock:** if paging has started and the finger moves back
   toward the page/out of the zone, the view settles on the page the selection is
   currently showing (snap, never a half-page) and stays there: no more paging in either
   direction until the finger dwells in a margin zone again. In particular, never slide on
   to the *next* page because the finger moved back across the page.
5. When the drag ends (finger lifts), the page is always on a boundary and the selection
   menu shows for the selection as today.

## Done when
- The behaviours above hold on the simulator for: selection starting on the first word of a
  line, handle drag to the right margin and back, handle drag to the left margin and back,
  a selection that legitimately spans two pages (dwell in margin → turns → finish selection
  → highlight saves with the full range), RTL/vertical books unaffected or noted.
- Tests for the zone/dwell/lock state machine (pure logic, unit tests) plus one UI or
  navigator-level test if feasible.
- Normal page swipes, tap turns, chrome taps, ink mode and the existing selection popover
  tests still pass.
- Report records the chosen zone width and dwell as owner-may-flip, and which formats had the
  problem.
