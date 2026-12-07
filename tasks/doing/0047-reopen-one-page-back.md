---
id: 0047
title: Reopening a book sometimes lands one page back
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0047-reopen-one-page-back
---

# 0047 — Reopen lands one page back (Eli 2026-12-07, phone, build c4ed0df7)

Steps Eli reports:
1. Open book A and turn to some page.
2. Go to the library and open book B.
3. Go to the library and reopen book A.

Result: book A opens **one page before** where he left it. He could reproduce it repeatedly, but not twice in a row. He used two EPUBs.

## Wanted
- Find the root cause. Candidates to rule in or out:
  - the position save on close/back is debounced or late, so the last page turn is lost;
  - the save happens off a stale locator;
  - restore by progression/CFI rounds back to the previous page (column/spread or fragment boundary);
  - a save fires during restore with the pre-restore location.
- Explain the "not twice in a row" pattern.
- Fix it so that reopening always lands on the exact page left, for EPUB (paginated) and PDF.

## Done when
- A failing test reproduces it, then passes. Use a unit test where possible, plus a UI test for open A → turn pages → library → B → library → A, and assert the page.
- Build passes and Fast is green. The report names the root cause.
