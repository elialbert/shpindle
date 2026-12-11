---
id: 0156
title: Keep the late-typography watch through a delayed refit
owner: claude-sonnet (worker vreader-0156)
depends-on:
branch: task/0156-late-typography-delayed-refit
---

Follow-up from the PR #158 review (round 4, P2). Small; Sonnet.

## Problem

`refitLines` in `vreader/Views/Reader/ReadiumReaderCoordinator+LineFit.swift` cancels the late-typography watch (`cancelLateTypographyWatch()`) whenever `delay > 0`. The watch is armed after a settings change whose fit was pulled before Readium applied the new CSS.

Sequence: settings change → early pull arms the watch → an orientation notification with no width change calls `refitLines(delay: 600_000_000)` → the watch is cancelled → that generic refit accepts a bridge sample with unchanged typography and never re-arms → the CSS lands late, still within the 2 s window. The page keeps the old bottom inset until some later refit.

## Wanted

- The pending typography check survives, or is handed to, a generic delayed refit in the same chapter, for the rest of its original window.
- A chapter change, a new settings change, and reader/book teardown still end it.
- No refit loop and no duplicate refits; a rotation that does change the width still measures after repagination.

## Tests

- Extend the delayed-CSS test in `vreaderTests/Views/Reader/ReadiumEPUBReopenPageTests.swift` with a generic delayed refit between the settings change and the CSS. It must fail on the code before the fix.
- Fast and ReaderRender through `guirun buildq`.
