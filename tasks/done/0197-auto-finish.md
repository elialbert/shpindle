---
id: "0197"
title: Mark a book finished automatically at its end (drop the "Mark as finished?" prompt)
owner: claude (worker vreader-0197)
depends-on: "0180"
branch: task/0197-auto-finish
difficulty: Sonnet
---
# 0197: auto-finish at the end of a book

## Why
Eli (2026-12-13), on the "Mark as finished?" prompt from 0180 (PR #200): "why do we
have a finished book prompt at all? just send it". Also folds in Codex PR #200
round-2 finding 15 (logs/vreader-pr200-review2.md): Readium positions are fixed
publication chunks, so the last screen of a short EPUB can start before the last
position, and a single-position book never trips the 98% threshold.

## Scope
1. Remove the "Mark as finished?" prompt. When the reader reaches the end of the
   book (EPUB: the existing 98% / last-position rule, plus the real end of the last
   spine item for short and single-position books; PDF: last page), set the reading
   status to finished and queue it for sync like a manual status change (§24).
2. Do it once per reading of the book: don't re-finish a book the user has since set
   back to reading/unread unless they reach the end again after moving away from it.
   Never downgrade a status.
3. Keep the signal tied to the current reader instance/book (token), off the
   page-turn hot path.
4. Conservative default (owner-may-flip): no toast or banner; the status shows in
   Book Details and the library as usual.

## Acceptance
- Unit tests for the end signal, including a short and a single-position book, and
  the "set back to reading, don't re-finish" case.
- A sim UI test: a short (2-chapter) EPUB becomes finished on its last screen and not
  before; no prompt appears.
- The status change syncs (existing reading-status sync path).
