---
id: 0122
title: Device library — robustness P2/P3s and manual intents (#116 deferred)
owner: claude-sonnet (worker vreader-0122)
depends-on:
branch: task/0122-device-library-followups
---

# 0122 — Device library follow-ups

Leftovers from the #116 (0107 device-library) review. The sync protocol is shpindex spec §21 (`elialbert/shpindex` docs/specs/sync-protocol.md).

## Wanted
1. **SHA from disk (P2):** after import, compute `fileSha256` from the downloaded file on disk, not from the server's list record. The record can change between the list and the download.
2. **One MainActor hop (P3):** do the final "is this book open?" check and the `removeItem` in the same MainActor hop, so a book opened in between is never deleted.
3. **Book id check (P3):** cross-check that the server book id is in the held/desired set before acting on it.
4. **deviceGone backoff (P3):** a 410 `deviceGone` currently ends the pass with no backoff, so it retries on every foreground. Back off, or stop until the device re-registers.
5. **Manual intents (§21.2):** deleting a pinned book locally should POST `evicted`, and downloading from the Shpindex sheet should POST `pinned`. This removes the known issue that a pinned book deleted locally re-downloads on the next foreground.

## Constraints
- No server changes. If §21.2 needs any, stop and report.
- Don't touch reader rendering or position code.

## Gates
- Fast plan passes.
- There are tests for each item:
  - 1: stale SHA;
  - 2: an open-book race;
  - 4: 410 backoff;
  - 5: intents posted, and a pinned delete does not re-download.

## Report
The usual `.task-report.md`, including the phone-check steps.
