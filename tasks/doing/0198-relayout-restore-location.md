---
id: 0198
title: Relayout restore reports the pre-rotation place (and can lose a move made during rotation)
owner: claude (worker vreader-0198, mini)
branch: task/0198-relayout-restore-location
depends-on: 0181
difficulty: Opus (restore/cover flow, timing)
---

# 0198 — Relayout restore delivers the pre-rotation place

## Why
Found by the 0181 audit (follow-up F1, logs/vreader-0181-report.md; found by reading, not measured).
`coverUntilRelaidOut` captures `navigator.currentLocation` before a width change, and `endRestore(reached: target)` delivers it. Readium's post-rotation location (same anchor, new progression) is dropped while covered (`locationDidChange` drops locations while `restoreTarget != nil`) and never re-reported (`notifiedCurrentLocation`). So:
- the page label and ink locator keep the old layout's progression until the next turn;
- worse, a turn or jump still loading when the width changes lands on X, but the old place O is delivered and stays the saved position, so close + reopen goes back to O.

## Where
- `Shpindle/Views/Reader/ReadiumReaderCoordinator+Restore.swift` (`coverUntilRelaidOut`, `endRestore`)
- `Shpindle/Views/Reader/ReadiumReaderCoordinator.swift` (`locationDidChange`)

## Do
- For a relayout restore (`hasRevealedPage`), deliver `navigator.currentLocation` read after `settledContentAnchor()` (with its anchor) instead of `target`.
- If the reader's move landed elsewhere during the cover, deliver that place.
- Keep the open restore delivering its target (deliberate).

## Acceptance
- [ ] Test in `ReadiumEPUBReopenResizeTests`: after the uncover, the last delivered progression equals `navigator.currentLocation`'s.
- [ ] Test: a swipe across a chapter edge followed by an immediate resize delivers (and saves) the new chapter.
- [ ] Both red before the fix. Fast + ReaderIntegration + ReaderRender green.
- [ ] Phone check: rotate mid-chapter, the page label matches; turn then rotate quickly, close, reopen lands on the new page.
