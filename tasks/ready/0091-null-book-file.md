---
id: 0091
title: Tolerate a null `file` / `search_index` in the library page
owner: claude-sonnet (coordinator t1b)
depends-on: none
branch: task/0091-null-book-file
---

# 0091 Robustness: a book with no EPUB breaks the library page

The server serializes `file: null` and `search_index: null` for a book with no EPUB
(spec §6 now allows it, shpindex #41). `ShpindexLibraryClient.swift` (~line 42) decodes `file`
as required, so one such book makes the whole library page fail to decode.

## Work
- Make `file` (and `search_index`, if decoded) optional in the client models.
- Such a book still shows in the library list, but can't be downloaded/opened: show it greyed or
  with a short "No file" note, and make tapping it do nothing harmful (no crash, no spinner forever).
- Check other decoders of the library/book payload for the same assumption.

## Tests
Decode a library page JSON fixture where one book has `file: null` and `search_index: null`:
the page decodes, the other books are intact, the null-file book is marked unavailable.
