---
id: 0034
title: SwiftData schema collapse (drop dead entities, rename ink `deleted`)
owner: codex (coordinator t1b)
depends-on: 0039, 0040, 0041
branch: task/0034-schema-collapse
---

# 0034 — SwiftData schema collapse

Audit 2026-12-06 move 9 (Eli approved). The cuts (0029/0039 CloudKit,
0040 web-novel/WebDAV, 0041 small cuts) left SwiftData entities and
properties nothing uses. This adds one schema version that drops them all at
once. **Risk: medium-high. It touches Eli's real library on the phone.**

## Scope
1. Add `SchemaV13` (current is V12) plus a migration stage V12→V13 that drops
   the dead entities: `BookSource`, `ContentReplacementRule`,
   `ReadingSession`, `ReadingStats`, `Collection` (if unused after 0041),
   CloudKit/sync metadata left from 0039, and leftovers such as
   `ChapterTranslation` / `ChatSession` if present. Also drop dead persisted
   properties on kept entities. Before deleting each one, grep to confirm it is
   unreferenced.
2. Rename `InkAnnotation.deleted` (it collides with a SwiftData/Core Data
   property name on iOS 26.5) to e.g. `isDeleted`/`tombstoned`, keeping
   `@Attribute(originalName: "deleted")` so existing values carry over.
   Un-skip the 7 ink tombstone tests that are skipped on iOS < 27 if they now
   pass on the iOS 26 simulator; say which runtime you tested.
3. Kept data must survive the migration intact: books (incl. file
   references), reading positions, highlights, notes/annotations, ink,
   bookmarks, Shpindex sync state/ids, and settings.
4. Optional, only if low risk: collapse V1–V9 into a baseline. The phone's
   store is at V12, so V12→V13 is the only stage that has to work on real data.
   If collapsing old versions adds risk, skip it and say why.

## Real-store test (required)
- Copy the app's data container from Eli's phone **read-only** (the phone is
  paired to the Air), e.g.
  `xcrun devicectl device copy from --device <id> --domain-type appDataContainer --domain-identifier com.elialbert.vreader --source "Library/Application Support" --destination <worktree>/.phone-store-copy`
  (`xcrun devicectl list devices` gives the id; adjust the source path to
  wherever the .store lives). Never write to the phone or install anything on it.
- Run the V12→V13 migration on a COPY of that store (a test or small harness
  that opens it with the new container). Report entity counts before and after
  for every kept entity. The counts must match, and a sample of
  positions/highlights/ink must be unchanged.
- The store copy is Eli's personal data. Never commit it, never move it
  outside the worktree, never put its contents in the report beyond counts,
  and delete it when done.

## Acceptance
- Build succeeds; Fast plan green (list failures that also fail on origin/main).
- New migration test V12→V13 on a synthetic V12 store, with all kept-entity
  fields round-tripped.
- Real-store copy migrated, with before/after counts in the report.
- grep: dropped entity names appear only in the old SchemaVn files (or nowhere if collapsed).
