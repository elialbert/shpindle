---
id: 0222
title: Update center shows who added a shared book
owner: claude (worker vreader-0222)
depends-on: booksync 0048 (book added_by in the feed), vreader 0219
branch: task/0222-update-center-adder
---

# 0222 "Eli added *The Witch*"

## Why (Eli, 2026-12-14)
0219's "new shared book" entries say "New book in the shared library" because the feed had no
adder. booksync 0048 adds `added_by {user_id, username}` (nullable) to book records.

## Work
- Decode `added_by` (optional) and word the entry "<Name> added *<Title>*". Use the team roster
  name or initial if there is one, else the username. Leave out books you added yourself (no
  entry). Fall back to today's wording when it's null.
- Tests: decode with/without the field, self-added filtered, wording.

## Done when
Tests green; phone check: a book added from the web as the other user shows "<name> added …".
