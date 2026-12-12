---
id: 0128
title: Tapping a not-downloaded book in the library should download and open it
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0128-tap-remote-only-book-downloads
---

# 0128 — Tap a remote-only book to download it

Eli, on the phone at e39ae93e (2026-12-10), after testing Remove download (#132 / 0125): "clicking the book in library should add it back, not give me an error saying to add it back".

After Remove download, a book is `.remoteOnly`: the row and reading data remain, but the file is gone. Tapping it in the library (grid and list) currently shows an error telling the user to re-add it.

## Required behaviour
1. Tapping a `.remoteOnly` book that is linked to a server book starts the download (the same path the Shpindex sheet's download uses). Show progress on the cell or a small inline indicator. When the download finishes, open the book at its saved position. If the user taps another book or leaves the library meanwhile, just finish the download and don't open it.
2. Tapping it again while it is downloading doesn't start a second download.
3. Offline or the download fails: show a short, non-blocking message ("Couldn't download — check your connection"). Don't show the "add it back" error. The book stays `.remoteOnly`.
4. A `.remoteOnly` book with no server link (it shouldn't happen, but guard against it): keep a clear message, worded so it doesn't blame the user.
5. Visual: a not-downloaded book should look not-downloaded (for example a cloud badge), if it doesn't already.

## Tests
- Unit: tapping a remote-only linked book calls the download, then opens it; a double tap makes a single download; a failure leaves it `.remoteOnly` and produces the friendly message.
- UI test if cheap: Remove download, then tap → book opens.

## Phone check
Remove download on a book, tap it in the library: it downloads and opens at the saved page with highlights intact. Try once in airplane mode: you get the friendly message, and it doesn't crash.
