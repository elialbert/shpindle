---
id: 0032
title: Remove TXT and Markdown support
owner: claude
depends-on: 0028
branch: task/0032-remove-txt-md
---

# 0032 — Remove TXT and Markdown support

Owner decision 2026-12-06 (audit move 6): cut both the TXT and the Markdown
reading engines. The app keeps EPUB (Readium), PDF and the Kindle import path.

## Scope
1. Delete the TXT engine (TXTChunkedReaderBridge, TXTReaderContainerView,
   NativeText*, `TextKit2Spike`, TXT view models, encoding detection used only
   by TXT) and the Markdown engine (parser, renderer, views), plus their tests.
2. Import: .txt and .md are no longer accepted (document picker UTTypes,
   share/open-in handlers, Info.plist document types / exported types,
   file-format sniffing). Importing one shows the existing "unsupported
   format" path, not a crash.
3. Existing library entries of format txt/md (if any exist on a device):
   they must not crash the library or the reader. Show them as unsupported
   (e.g. opening shows a short "This format is no longer supported" message)
   and let the user delete them. Do NOT remove enum cases that are persisted
   in SwiftData or synced (keep the raw values decodable); schema changes are
   task 0034's job.
4. Remove TXT/MD-only settings, feature flags, DebugBridge commands, test
   fixtures, and the format-specific branches in shared code (reader
   dispatch, search indexing, TTS text extraction, highlights/positions,
   overlay tap handling). Keep anything shared with EPUB/PDF.
5. Shpindex (server) is out of scope; if the server can send txt/md books,
   the app should treat them as unsupported (item 3), not crash.

## Acceptance
- Build succeeds; Fast test plan green (except failures that also fail on
  unmodified origin/main — list them).
- `grep -ri` for the deleted type names finds nothing in app or test code.
- Importing a .txt in the sim is refused cleanly; an EPUB still opens.
- Report: lines removed, files deleted, what was kept and why.
