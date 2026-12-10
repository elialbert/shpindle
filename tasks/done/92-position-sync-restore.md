---
id: 0092
title: Reading positions never reach Shpindex; restore recent unfinished books on a new device
owner: claude-opus worker vreader-92 (mini)
depends-on: none
branch: task/92-position-sync-restore
---

# 0092 Position sync end to end, then new-device restore

## Finding (coordinator, 2026-12-10, production server)
The server has 855 books and 8 annotations, but **0 rows** in `positions`, `device_positions`,
`book_states` and `device_library_activity`. The old iPhone app (device "iPhone", seen through
2026-12-09) was signed in and reading daily, yet never pushed a single position. The new install
pulls `/v1/sync/changes` and `/v1/team/changes` successfully but has nothing to restore.

## Work
1. **Root-cause why positions are never pushed.** Trace it from a page turn in a book that came
   from the Shpindex library through to the push op and the server's handling of it. Candidates
   include: the book not linked to its server `book_id`, the position push never queued or
   gated off, the op rejected by the server, or the outbox never flushed. Prove the cause with a
   test before fixing it. Check the server side (booksync spec `docs/specs/sync-protocol.md`, the
   position op) only as far as you need to confirm what the client must send. Do not change
   the server unless the server is wrong, and if it is, say so in the report rather than editing
   booksync here.
2. **Fix it** so that reading a linked book pushes its position (debounced, as the spec allows),
   and a fresh device pulls positions for books it has.
3. **New-device restore (Eli 2026-12-10):** "default on a new device should probably be to
   download books that have recently been opened and not finished. say last 60 days."
   - After the first successful sign-in and sync on a device with an empty local library,
     download the books whose latest synced position is newer than 60 days and not finished. Use
     the progress field the spec defines; treat ≥ 98% or an explicit finished flag as finished.
   - Then open them at the synced position.
   - Use the existing download path, run it in the background, and show it in the library like a
     manual download.
   - Keep the 60 days as a named constant. A settings toggle is optional; default on.
   - Never re-trigger once the device has a local library, or after the user deletes those books.
4. Copy Logs lines for position push and pull results (counts, errors) so Eli can confirm it
   on the phone.

## Tests
- A unit or integration test that fails before the fix and shows a position push for a linked
  book reaches the outbox and is encoded as the spec requires.
- Restore selection: within 60 days and unfinished → chosen; older, finished, or missing a file
  (0091) → skipped; it runs once.

## Gates
Fast plan passes; root cause stated with evidence in the report; phone check written.
