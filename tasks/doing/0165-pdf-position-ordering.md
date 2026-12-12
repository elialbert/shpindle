---
id: 0165
title: PDF position/history close-reopen ordering (0160 leftovers)
owner: claude (worker vreader-0165)
depends-on: none
branch: task/0165-pdf-position-ordering
---

Follow-up to #169 (0160). Codex round-2 P2s deferred under the 2026-12-11 round cap; details in
`logs/vreader-pr169-review-2.md` and `logs/vreader-pr169-disposition.md` (coordinator side; the worker
gets the relevant text in its brief). Eli's bar: "it should be as hard as possible to lose ones place".

## Do
1. A page turn at a boundary that doesn't move the page (Previous on page 0, Next on the last page)
   must not count as navigation: closing before install must not overwrite the saved page with 0.
2. The reopen barrier must also wait for the previous reader's position save (`viewModel.close()`),
   not only the early-history save, so a fast close-then-reopen never restores a stale position.
3. Order each session's opening snapshot before that session's own position writes, so a delayed
   snapshot can't read its own write and lose the departure page.

## Acceptance
- [ ] A unit test for each item that fails on main and passes on the branch (gated/delayed fake loads,
      as in `PDFJumpHistoryDurabilityTests`).
- [ ] Fast green; existing PDF link/jump UI tests still pass.
- [ ] No PDF open timing change beyond noise (2 runs each, once at the end).
