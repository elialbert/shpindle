---
id: 0125
title: Device library — non-destructive "Remove download" + gate manual intents on sync
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0125-device-library-remove-download
---

# 0125 — #128 (0122) deferred follow-ups

Review files: factory `logs/vreader-pr128-review*.md`, `logs/vreader-pr128-disposition.md`.

## 1. "Remove download" (item 7)
Today, the library's manual removal calls the destructive `deleteBook`, which cascades positions, highlights, notes and bookmarks. For a book that is on the server (Shpindex-synced), add a **Remove download** action next to Delete, in the list swipe actions and the grid context menu.
- It uses the device-library evict path: remove the local file, post `evicted` (§21.2), and keep the Book row and all reading data.
- The book can be re-downloaded from the Shpindex sheet.
- Keep the existing Delete, with its confirmation, for really deleting the book.
- Books that are local only get no new action.

Tests:
- Evicting keeps the positions, highlights, notes and bookmarks, and posts `evicted`.
- Delete behaves as before.

## 2. Gate manual intents on sync ((d))
`ShpindexDeviceLibrary.swift` (~line 176) queues manual intents into an active pass before ordinary sync has succeeded, so that pass can flush them first. Gate `flushManualIntents` on the sync prerequisite for active passes.

Regression test: block ordinary sync, then assert that no manual-intent POST is sent.

## 3. Tighten the TTS remote-command test (#130 P2)
`TTSArtworkIsolationTests.swift:35` calls `dispatch` directly and only checks its unconditional `.success`. Instead, call the closure that `commandHandler` returns, off the main thread, and await an effect you can observe on the MainActor (the handler ran).

## Gates
- Fast plan green.
- Every xcodebuild via `guirun buildq`.
- No synthetic CPU load on the shared mini.

## Phone check (for Eli)
On a synced book that has highlights: long-press it, choose Remove download, and confirm the file is gone. Re-download it from the Shpindex sheet. The highlights and position should still be there.
