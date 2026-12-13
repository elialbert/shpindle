---
id: "0192"
title: Cancel-aware spread waiters (go(to:)/waitUntilShown)
owner: claude sonnet worker vreader-0192 (coordinator t1b)
depends-on: "0178"
branch: task/0192-cancel-aware-spread-waiters
---
# Follow-up from PR #189 (0178) round-2 Codex review (P2)
Timeout/cancellation of an on-demand early turn leaves suspended work behind. `PaginationView` `Gate.finish()` (around PaginationView.swift:560) cancels the turn's load task, but the production `EPUBSpreadView.go(to:)` and `waitUntilShown()` waits are plain continuations with no cancellation handling, and the timeout deliberately keeps the stalled spread. If that spread never loads or fails, each retry adds another suspended task + waiter until the spread is removed (navigation itself recovers).
Do: make each go(to:)/waitUntilShown waiter cancellation-aware (withTaskCancellationHandler; remove and resume it exactly once, while shared preloading of the spread continues). Extend the `PaginationViewPreloadTests` timeout/cancellation tests to assert pending-waiter counts return to baseline and that a later failure/clear cannot double-resume. Fast tests only unless the fix touches rendering. Review log: ~/factory/logs/vreader-pr189-review-fixes.md.
