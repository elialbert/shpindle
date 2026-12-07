---
id: 0029
title: Upload phone-imported books to Shpindex (+ one-time backfill)
owner: claude (Opus)
depends-on: 0024, 0025
branch: task/0029-upload-on-import
---

# 0029 — Upload phone-imported books to Shpindex

Owner decision 2026-12-06: books imported directly on the phone must reach
Shpindex. Today the app only syncs ink (0024) and can browse/download (0025).

## Wanted
- When signed in to Shpindex, every book imported on the device is uploaded
  with the resumable upload protocol (booksync spec §10.2; §10 generally),
  in the background, resuming across app restarts and network loss.
- Dedupe: if the server already has the file (hash/ETag/whatever §10 defines),
  don't upload; link the local book to the server book id (the same linking
  0025 uses for downloaded books).
- One-time backfill: on sign-in (or first launch after this ships), queue
  every local book that has no server id and isn't on the server.
- Signed out: nothing uploads; queued work resumes after sign-in for the same
  account only (never upload to a different account).
- Visible but quiet status (e.g. per-book cloud badge or a count in the
  Shpindex library/account screen); failures retry with backoff, no alerts.

## Constraints
Security-sensitive (auth + uploads): token only in Authorization header,
only to the configured Shpindex base URL, no file leaves the sandbox except
as the upload body, bounded memory (stream/chunk, no whole-file Data for big
books), sign-out cancels in-flight uploads.

## Done when
Unit tests cover chunking/resume, dedupe, account switch, sign-out cancel;
app builds; targeted + Fast tests pass; on the simulator against a local or
stubbed server a newly imported EPUB ends up linked to a server id.
