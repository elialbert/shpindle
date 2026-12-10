---
id: 0099
title: Teammate annotations (read-only, 0016 scope 3)
owner: claude-sonnet-5.5 (vreader-0099 worker, via coordinator t1b)
depends-on: 0016, 0095
branch: task/0099-teammate-annotations
---

# 0099 — Teammate annotations (0016 scope 3)

Task 0016 (#106) shipped teammate presence: progress-bar initials, the same-page chip, the "Show teammate presence" setting, and the team fetch/cache. It deferred scope 3, which is this task.

## Wanted
1. Fetch teammates' highlights and notes for the open book from booksync `GET /v1/books/{id}/team/annotations` (see the booksync spec, `docs/specs/sync-protocol.md` in elialbert/shpindex). Refresh on book open and on the presence poll cadence 0016 uses. Reuse 0016's team client and cache where possible.
2. Render them in the reader (EPUB and PDF where the locator allows) in a slightly different shade from your own highlights, with a small initial badge (the teammate's initial, as in 0016's markers).
3. **Read-only.** Tapping one shows the text/note and who made it, with no edit, delete or recolour action. They never enter your own annotation store as your rows, your sync feed, or the upload/push queue (0095's annotation sync).
4. Offline: show the last cached copy, no error UI. Solo user (no team): nothing renders. "Show teammate presence" off hides them.
5. If the user's own highlight overlaps a teammate's, the user's own stays on top and keeps its menu.

## Constraints
- Task 0098 (annotation sync follow-ups) is running in parallel and edits the annotation sync engine. Avoid editing the sync push/pull files; keep teammate annotations in their own model/cache and renderer layer.
- Don't change the booksync server.

## Gates
- The Fast test plan passes.
- Tests prove: teammate annotations can't be edited or deleted; they never appear in the user's own store, sync rows or push queue; offline shows the cache with no error UI; a solo user sees nothing; the setting off hides them.
- Simulator check against a two-user fixture server; screenshot paths in the report.

## Report
Changes, gates, tests, risks, and a phone check for Eli.
