---
id: 0160
title: PDF jump history durability and open races
owner: claude-opus-5-5 (worker vreader-0160)
depends-on: none
branch: task/0160-pdf-history-durability
---


Follow-up to #166 (0159). The Codex round-3 P2s were deferred under the round cap; details are in
`logs/vreader-pr166-review-3.md` (coordinator) and `logs/vreader-pr166-disposition.md`.
Eli's bar: "it should be as hard as possible to lose ones place".

## Do
1. **Closing a PDF before history installs must not lose jumps.** Today the close-flush goes
   through a persister that stays nil until installation, so jumps made during the open
   (search result, Go, link) disappear. Queue them durably, or install the persister before
   the reader accepts navigation.
2. **Read the opening position from one snapshot.** Today the displayed page comes from
   `restorePosition()` and history from `savedPositionSnapshot()`. Use the same one.
3. **The one-second reveal deadline must not reintroduce page 0** as the origin of an early
   Go/jump. Highlights being non-nil does not prove the opening position is known.
4. **The final reveal must never reverse navigation the reader already made**, including
   navigation before the deadline.
5. Dragging after touching a PDF link must not record ordinary scrolling as a jump. Only a page
   change caused by following the link counts.

## Acceptance
- [ ] Unit tests for each of 1–5 (fake persister / delayed loads); 1 also has a close-then-reopen test.
- [ ] Fast + ReaderRender green; UI test from 0159 (pdf-links) still passes.
- [ ] No change to PDF open timing beyond noise.
