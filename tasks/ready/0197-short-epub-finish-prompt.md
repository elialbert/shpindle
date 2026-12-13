---
id: "0197"
title: Offer "Mark as finished?" at the real end of short EPUBs
owner:
depends-on: "0180"
branch:
---
# 0197: end-of-book signal for short EPUBs (from PR #200 review)

## Why
0180 (PR #200) shows "Mark as finished?" when Readium's `totalProgression` reaches 98%
or the start of the last position in the page map. Codex round-2 review finding 15 (P2,
logs/vreader-pr200-review2.md): Readium positions are fixed publication chunks, not
rendered screens, so the last screen of a short EPUB can start before the last position,
and a single-position book (last fraction 0) is rejected as a threshold. Those books
never get the prompt; the status picker in Book Details still works.

## Scope
1. Detect the true end of the publication in the EPUB reader (e.g. the navigator reports
   the last spine item scrolled/paginated to its final screen, or a forward turn at the
   end is refused) and use it as the finish-prompt signal alongside the 98% rule.
2. Handle single-position books.
3. Keep the signal tied to the current reader instance/book (token), off the page-turn
   hot path.

## Acceptance
- Unit tests for the threshold/end-signal logic, including a single-position book.
- A sim UI test: a short (2-chapter) EPUB shows the prompt on its last screen and not
  before.
