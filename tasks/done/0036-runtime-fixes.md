---
id: 0036
title: Runtime follow-ups (search indexing, Keychain, slider, launch migrations)
owner: claude
depends-on: 0028
branch: task/0036-runtime-fixes
---

# 0036 — Runtime follow-ups

Audit 2026-12-06 move 13 (Eli approved all cuts).

## Scope
1. Search indexing: stop indexing the whole library after a bulk import; index
   a book lazily (on open, or when it's first searched). Replace the 20 s poll
   in its test with an injected signal or continuation. Note: task 0012 fixed a
   BackgroundIndexing failure; read its tests first.
2. Move Keychain reads off the main thread (Shpindex token etc.), and add
   jitter to the Shpindex sync retry backoff.
3. Debounce the reader font-size slider so dragging doesn't re-layout on every tick.
4. Delete one-shot launch migrations/cleanups that have already run on Eli's
   phone (e.g. AIRetirementCleanup from 0009). List each one you delete and
   why it's safe. Keep `WebDAVProfileMigrator` alone; task 0040 deletes it.
5. Don't touch WebDAV/backup, book sources, OPDS, stats, HTTP TTS, Settings
   layout, DebugBridge or build settings (other open tasks).

## Acceptance
- Build succeeds; Fast test plan green (except failures that also fail on
  unmodified origin/main; list them).
- The indexing test no longer sleeps or polls on wall-clock time.
- Report: each change, with before/after behaviour.
