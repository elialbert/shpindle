---
id: 0101
title: Position offers — Go/Stay on conflict (spec §16.6, #101 P2-2)
owner: claude-opus (worker vreader-0101)
depends-on: 0092
branch: task/0101-position-offers
---

# 0101 — Position offers: Go/Stay (spec §16.6)

From the review of #101 (0092 position sync), P2-2: a position `conflict` on push, or a pulled position arriving while the local position has a pending op, currently drops the newer local position, and there is no offer UI. The spec is `docs/specs/sync-protocol.md` in elialbert/shpindex, §16 item 6 and the §8 position rows; quote them in your report.

## Wanted
1. Never overwrite the local position in those two cases. Record an **offer** `(book_id, server rev, locator, device name)`, persisted so it survives relaunch (one per book; a newer rev replaces an older one).
2. When the book is open, or next opened, show a small non-modal prompt (banner/toast in the reader, theme-aware, not blocking page turns): "Your <device> is at <chapter> (<NN>%). Go there?" with **Go** and **Stay**.
   - Go: navigate to the offered locator, set it as the local position, push with `base_rev` = offer rev.
   - Stay: push the local position with `base_rev` = offer rev.
   - Dismissing without choosing keeps the offer for next open; an answered rev is never offered again.
3. If the local position has no pending op, a pulled position is still adopted silently (today's behaviour). Background syncs never move the reader.
4. Works for EPUB and PDF locators.

## Constraints
- Keep the change inside position sync and the reader overlay; don't touch annotation sync (0100 may still be in review).

## Gates
- The Fast test plan passes (re-run after any rebase); `--plan ReaderRender` passes.
- Tests: conflict keeps local and records an offer; pull-with-pending records an offer; no-pending pull adopts silently; Go and Stay push with the right base_rev; answered rev not re-offered; offer persists across relaunch; newer offer replaces older.
- Simulator check of the prompt (light and dark), screenshot paths in the report.

## Report
Changes, gates, tests, risks, phone check (two devices).
