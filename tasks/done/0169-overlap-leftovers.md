---
id: 0169
title: Teammate overlap leftovers (0166 round-2 P2s): FXL iframe hit test, total-only ordering scale
owner: claude (worker vreader-0169)
depends-on: 0166
branch: task/0169-overlap-leftovers
---

Deferred P2s from PR #171 round 2 (`logs/vreader-pr171-review-2.md`, review-round cap tightened 2026-12-11).

## Do
1. FXL EPUB hit test: `ReadiumDecorationHighlightAdapter+Overlap.swift` returns early whenever the
   main frame exposes `readium.getDecorations`. Readium 3.9 injects that API into the FXL wrapper too,
   with empty groups, so text taps return `[]`. Select the resource iframe before accepting the
   wrapper's result; convert coordinates.
2. `MergedAnnotationList.swift` (~213): rows with total progression only are keyed `total * spine.count`
   while rows with local progression use the actual chapter position; scales differ with unequal-length
   chapters (ch1 = 90% of book: total 0.45/local nil keys 0.9, total 0.54/local 0.6 keys 0.6 and sorts
   first). Use one consistent position scale; add that regression test.

## Acceptance
- [x] FXL EPUB fixture: text tap returns the overlap list.
- [x] Unit test for the unequal-chapter mixed-position ordering case.
- [x] Fast green.
