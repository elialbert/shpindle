---
id: 0236
title: Update center shows teammates' new notes and highlights on shared books
owner: claude (worker 0236)
depends-on: []
branch: task/0236-update-center-team-notes
---

# 0236 Update center shows teammates' new notes and highlights

## Why
Eli (2026-12-18): "should updates be showing new notes from team on shared books? i think it
should. it doesn't seem to be". Confirmed by reading: `UpdateEntryKind` has only `sharedBook`,
`positionMoved`, `highlightsMoved` (own devices) and `syncProblem`.
`PersistenceActor.applyIncrementalTeamPull` (PersistenceActor+InkReconcile.swift) applies teammate
annotations (`TeammateInkAnnotation` rows) but never builds update drafts, so teammates' new
notes, highlights and replies never reach the update center.

## Do
1. New `UpdateEntryKind.teamAnnotations` (raw value stable, additive; check whether the
   SwiftData model stores `kind` as a String: no schema migration should be needed — confirm)
   and a new `UpdateCategory.teammates` with its Settings toggle next to the existing ones
   (default ON).
2. In `applyIncrementalTeamPull`, after the save (same pattern as the own pull: recording never
   fails the sync, only for incremental pulls not the first full/snapshot team pull, so joining a
   team doesn't flood the list), build one draft per (teammate, book) — or per book if the
   dedupe key can only be (kind, book); pick the simpler one that still names who — for
   UPSERTS that are NEW annotations (not edits re-sent, not deletes, not evictions, not the
   user's own rows). Detail text, e.g. "Sara added 3 notes" / "Sara highlighted a passage" /
   "Sara replied to your highlight" (replies come from task 0227's reply model; include them if
   they arrive through this feed). Name = the teammate's display name already used by the
   team-presence/teammate chip UI.
3. Only for books on this device (same rule as `highlightsMoved`: recordUpdates drops drafts
   without a local book). Dedupe like the other kinds (one unread row per kind+book, refreshed
   with a running count if cheap).
4. Tapping the row opens the book (existing `.book` destination). Bonus if cheap: open at the
   newest annotation's location, else just open the book. Icon: e.g. "person.2" or
   "text.bubble".
5. TestSeeder: add a seeded teamAnnotations entry so the UI test harness shows it.

## Tests
- Unit: incremental team pull with a new teammate note on a local book → one entry with the
  teammate's name; own-user rows, deletes, evictions, re-sent edits and books not on device →
  none; category off → none; first/snapshot team pull → none; two notes → one row (dedupe).
- UI/runtime: the update center shows the seeded team row and tapping it opens the book.
- Fast plan green.

## Phone check
Have Sara add a note in a shared book; within a sync the bell/updates list on Eli's phone shows
"Sara added a note" for that book; tapping opens it.
