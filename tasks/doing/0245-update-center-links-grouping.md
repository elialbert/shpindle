---
id: 0245
title: Update center teammate notes: tap opens the page with the note open; group by when the teammate wrote them
owner: claude (coordinator t1b)
depends-on: []
branch: task/0245-update-center-links-grouping
---

# 0245 Update center: deep links + clearer grouping

## Why
Eli (2026-12-20): "notification center entries should link to the page in question, with the note
open. also can you adjust the grouping better? i'm not really understanding the accordion setup.
take a look at my current view of sara's recent notes and you'll see. there's like a big group of
the most recent ones and it's not clear why they're grouped together the way they are"

Cause (coordinator read): `PersistenceActor.teamNoteDrafts` makes ONE row per book per sync pull,
holding whatever arrived in that pull. So a row's members are "what this phone happened to fetch
together", not anything Sara did; after the phone is offline or closed for a while, everything
lands in one big row. Rows are then grouped by day of *arrival* (`UpdateCenterView.groupedByDay`,
`createdAt`), and each row expands to an accordion (`UpdateCenterTeamNotes`) split by read/ahead.

## Do
1. **Group by the teammate's writing session, not by sync pull.** A row = one teammate, one book,
   one session: consecutive notes/highlights by that person whose created times are within
   45 min of the previous one (owner-may-flip constant). Notes from a later pull that continue an
   existing session (within 45 min of its last note) join that row (row moves to the top, stays
   unread) instead of making a new one. Use the annotation's own created_at from the server row
   for times and for day sections (not arrival time).
2. **Row header says why they're together:** e.g. "Sara · 6 notes in <Book>" with a second line
   "Ch. 12–13 · Sat 3:10–3:52 PM" (chapter range from the notes, time span of the session).
   Single-note rows show the chapter and time. Keep unread dot / mark-read behaviour.
3. **Deep link:** tapping an individual note/highlight inside an expanded row opens that book at
   that annotation's location with the note card open (the same highlight card/popover the reader
   shows when you tap a highlight). Works from a cold reader (book not open) and when the same book
   is already open (navigate, then present). Keep "Open book" (opens at the saved place). PDF:
   go to the page and open its note sheet/card. Ahead-of-you items stay hidden until revealed;
   tapping a revealed ahead item navigates there too (that is an explicit choice).
4. Migrate existing rows sensibly (re-group stored notes on first launch, or leave old rows as
   they are and apply the new grouping to new arrivals — pick the cheaper honest option and
   report it).
5. Telemetry: log the deep-link open (book, annotation id, found/not found, card presented).

## Done when
- Unit tests for session grouping (gap split, join across pulls, two teammates, two books, day
  section by created_at) and the header text.
- A UI test: seeded teammate notes → open update center → expand row → tap a note → reader shows
  that page with the note card open (EPUB); and the already-open-book path.
- Fast plan passes. Report includes a screenshot description of the new list.
