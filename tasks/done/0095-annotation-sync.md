---
id: 0095
title: Sync highlights, notes and bookmarks with Shpindex
owner: claude-opus (worker vreader-0095)
depends-on: 0092
branch: task/0095-annotation-sync
---

# 0095 — Sync highlights, notes and bookmarks with Shpindex

Requested by Eli and Sara (2026-12-09): Sara's annotations never reach the server. Task 0092 found the cause: the app only syncs `kind: "ink"` annotations. Highlights (`Highlight`), notes (`AnnotationNote`) and bookmarks (`Bookmark`) are stored locally and never queued. See logs/vreader-0092-report.md, "Coordinator note: annotations". The spec's `annotations` table already covers all four kinds, and the server needs no change.

Spec: `docs/specs/sync-protocol.md` in the shpindex repo, §5 (data model, annotations), §6 (locators, `text.highlight`), §7 (change feed / ops), §8 (conflict rules), §9 (tombstones), §16 (client obligations). Copy the sections you need from the coordinator's booksync clone if they are not vendored.

## Scope
1. **Push:** creating, editing (colour, note text) or deleting a highlight, note or bookmark on a book linked to Shpindex queues an op in the existing outbox path that 0092 extended (alongside ink and position). Deletes send tombstones.
2. **Pull:** adopt remote highlights, notes and bookmarks from the change feed into the local stores. They render in the reader and the annotations list without reopening the book where practical. Apply §8 field-level conflicts and tombstones. Never duplicate an annotation that is already local: keep a stable id mapping between local and server.
3. **Backfill:** on the first sync after upgrade, push existing local highlights, notes and bookmarks for linked books once, guarded by a per-device flag, so Sara's and Eli's existing annotations reach the server.
4. **Locators:** encode EPUB highlights as `text.highlight` locators per §6. PDF highlights must round-trip with the locator form the spec gives for PDFs. If none fits, push them with the closest spec form and note the gap in the report.
5. **Copy Logs:** extend 0092's per-sync lines with counts pushed and pulled per kind, and a backfill line. Drop the "not synced" warning line.
6. **Tests first:** write failing tests for push, pull, conflict, tombstone, backfill-once and idempotent re-pull, then make them pass.

## Gates
- The Fast test plan passes. The new tests cover each scope item.
- On a sim against a local or desktop Shpindex: a highlight, note and bookmark made on device A appears on device B (simulate with a second sim, or with a fresh install of the same sim pulling), and a delete propagates.
- No regression in ink or position sync tests.

## Report
Changes per scope item, gates, tests (counts), risks (migration and backfill on real data, conflict edge cases), and a phone check for Eli and Sara: make a highlight on one phone and see it on the other.
