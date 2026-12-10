---
id: 0100
title: Annotation push reentrancy + merged-note size (#107 P2s)
owner: claude-opus (worker vreader-0100)
depends-on: 0098
branch: task/0100-annotation-push-reentrancy
---

# 0100 — Annotation push reentrancy and merged-note size (#107 review P2s)

From the review of #107 (0098), `~/factory/logs/vreader-pr107-review.md` (the brief inlines what you need).

## Scope
1. **Reentrancy (correctness, P2):** `claimAnnotationOpsForPush` now awaits the OPF-dir zip read (for legacy href conversion) between reading the pending states and saving them. Because the sync engine is an actor, another call can run during that await, so a concurrent local edit can be dropped, or a create followed by a delete can be resurrected. Fix: resolve the OPF dirs for the affected books *before* fetching/claiming states (or cache them per book up front), so there is no suspension point between reading states and saving the claim. Audit the other push/pull paths for any similar await-between-read-and-save introduced by 0098.
2. **Merged note size (P2):** pulled notes over 64 KiB are currently skipped (local kept), but spec §8 (`docs/specs/sync-protocol.md` in elialbert/shpindex) allows merged notes up to 128 KiB. Accept server notes up to 128 KiB; log a warning above 64 KiB; skip-and-keep-local only above 128 KiB.
3. P3s if cheap: item-7 re-queue can use `pendingDelete = !serverDeleted`; add a batch-lookup test above 400 ids; `containerRelativeHref` must not prefix hrefs that are already container-relative and lie outside the OPF dir.

## Gates
- The Fast test plan passes (re-run after any rebase).
- A test that interleaves a local edit (and a create→delete) with a push claim that suspends on the OPF read, proving nothing is lost or resurrected.
- Tests for the 64/128 KiB boundaries.

## Report
Changes, gates, tests, risks, phone check.
