---
id: 0040
title: Remove web-novel sources and WebDAV backup
owner: claude
depends-on: 0032, 0039
branch: task/0040-remove-webnovel-webdav
---

# 0040 — Remove web-novel sources and WebDAV backup

Audit 2026-12-06 move 7a (Eli approved all cuts). Shpindex replaces both
backup and remote download; the web-novel engine is untrusted-input parsing
code Eli never uses.

## Scope
1. Delete BookSource/Legado (the web-novel rule engine, Settings > Book
   Sources) with its views, services, tests and fixtures.
2. Delete WebDAV backup and restore (BackupProvider/WebDAVProvider, selective
   restore, backup catalog, `WebDAVProfileMigrator` and its launch call), and
   WebDAV lazy download (remote-only rows + finalizer), with their settings
   rows, DebugBridge commands and tests.
3. FIRST check whether the Shpindex download/upload code (ShpindexLibrary*,
   upload-on-import, ShpindexSync*) reuses any lazy-download, ZIPReader/
   ZIPWriter or backup code. Anything shared stays; list it in the report.
4. Drop `NSAllowsArbitraryLoads` from Info.plist/project.yml if nothing else
   needs it (Shpindex is HTTPS). If something does, keep it and say why.
5. Do NOT remove SwiftData entities or persisted properties (`BookSource`,
   remote-only/lazy fields); leave them unused for task 0034. Rows that are
   remote-only today must still open or show a sensible state, never crash.
6. Do not touch OPDS, replacement rules, HTTP TTS, collections, stats,
   AutoPageTurner or the Settings layout (task 0041 does those).

## Acceptance
- Build succeeds; Fast test plan green (except failures that also fail on
  unmodified origin/main; list them).
- grep for WebDAV, BookSource, Legado finds nothing in app or test code
  (except kept SwiftData fields, listed in the report).
- Report: lines removed, files deleted, what was kept and why.
