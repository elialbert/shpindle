---
id: 0025
title: Shpindex library — browse and download books from the server
owner: codex
depends-on: 0024 (shpindex sign-in, merged)
branch: task/0025-shpindex-library
spec: shpindex docs/specs/sync-protocol.md §4 (book identity), §10.3 (download), §11 (GET /v1/books, pagination), §15 (errors)
---

# 0025 — Shpindex library: browse and download books from the server

## Problem

Once a user has signed in to a shpindex server (0024), the books on that
server are invisible in the app. Getting a book onto the phone means
finding the file some other way and importing it. Owner wants this to be a
first-class experience: connect a shpindex, see your library, tap to read.

## Wanted

1. **Server library view.** When signed in, the library has a clear way to
   see the server's books (a "Shpindex" section/tab or a segmented control
   on the library screen; pick what fits the existing UI). It lists
   `GET /v1/books` (sort title/added/recent, `q` search, paginated with
   `page_token`, infinite scroll), with covers from `GET /v1/books/{id}/cover`
   (cached on disk, `ETag`/`If-None-Match`), title and authors. Books already
   on the phone show as downloaded/"On this phone".
2. **Download.** Tapping a server book downloads it (`GET /v1/books/{id}/file`)
   with visible progress, resume via `Range` + `If-Range` on interruption,
   and sha256 verification against the book's `file.sha256` before import
   (§10.3). Then import it through the app's normal import path and open it.
   Allow several queued downloads; cancel works.
3. **Identity link.** A downloaded book is linked to its server `book_id`
   (and sha256, §4) so ink sync, and later position/annotation sync, attach to
   the right server book. If the phone already has a local book with the same
   sha256, link it instead of duplicating it.
4. **States.** Signed out: the server view is hidden (no network calls).
   401 → the same re-login path as 0024. Offline/server errors: an inline
   retry, not an alert loop. Empty library: a short message.
5. **Downloaded-book handling.** Deleting the local copy doesn't delete it on
   the server; the book stays listed as available to download.

Out of scope: uploading phone books to the server, metadata edits, a full
book-sync change feed for the library (later task), auto-downloading
everything. Default (owner-may-flip): download on demand only.

## Done when

- Signed in, the server library lists books with covers, search and paging,
  and a tap downloads, verifies, imports and opens a book.
- Interrupted downloads resume; a corrupted file (sha mismatch) is rejected
  and retried, never imported.
- Downloaded books carry the server `book_id`; ink drawn on one syncs to that
  book on the server.
- Tests with the fake transport: listing/pagination, ETag cover cache, Range
  resume, sha mismatch, dedupe by sha256, signed-out makes no calls, 401 path.
- Builds; existing tests pass.
