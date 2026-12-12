---
id: 0164
title: Teammate notes in the Highlights list, and every overlapping note reachable from the page
owner: claude (worker vreader-0164)
depends-on: none
branch: task/0164-teammate-annotations
---

## Goal
Eli 2026-12-11: "the main annotations book page should show team annotations. and when highlights
overlap, we should show all overlapped notes and annotations and who they're from."

Found on the phone (separate investigation, 2026-12-11): Sara's 3 shared notes sync fine (her notes are
fetched about every 40 s and they draw on the page with an "S" badge), but:
1. The book's Highlights/Notes list shows only the reader's own annotations.
2. Where a teammate highlight overlaps one of yours, taps on the overlap go only to yours. A teammate
   highlight fully covered by yours (same sentence) is unreachable, badge included. Real case: the
   "YES. YOU ARE HIM, TOO…" highlight in Ch. 3.

## Do
- **Highlights/Notes list:** include teammates' highlights and notes, merged in reading order
  with yours. Each row shows who it's from (name + their colour/badge). Teammate rows are
  read-only (no edit/delete), and tapping one jumps to it (recorded in jump history like other list
  jumps, see 0159). Add a filter: All / Mine / each teammate (default All). Honour "Show teammate
  presence": when it's off, the list hides teammate rows too.
- **Overlaps on the page:** a tap on a spot covered by more than one annotation (yours and/or
  teammates', any number) opens one popover listing EVERY annotation at that spot: author (name +
  colour), the highlighted text, and the note if any. Each one opens its usual detail (yours editable,
  theirs read-only). A single annotation at the spot keeps today's direct behaviour. Teammate badges
  stay visible and tappable even when fully covered by your highlight (e.g. offset or stacked
  badges).
- EPUB and PDF both.
- Default design calls (owner-may-flip, list them in the report): merged list with filter rather
  than a separate section; overlap popover ordered yours first, then teammates by position.

## Acceptance
- [x] Unit tests: list merge/order/filter/presence switch; overlap hit-test returns all annotations
      at a point (own+teammate, teammate+teammate, full cover).
- [x] UI test with a fixture where a teammate highlight exactly covers yours: tap shows both,
      and the teammate note opens.
- [x] ReaderRender green; teammate badge visible under a full cover in a render probe.
- [ ] Phone check for Eli in the report: Ch. 3 "YES. YOU ARE HIM, TOO" shows both notes.
