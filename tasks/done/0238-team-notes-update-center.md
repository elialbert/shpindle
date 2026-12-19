---
id: 0238
title: Teammates' new notes never reach the update center
owner: claude (worker vreader-0238)
depends-on: []
branch: task/0238-team-notes-update-center
---

# 0238 Teammates' new notes never reach the update center

## Why
Eli (2026-12-19), after 0236 (update center shows teammates' new notes, merged #244, on both
phones since 12-18): "neither of us are seeing anything in notification center yet despite
leaving notes". (He means the in-app update center; the app has no iOS notifications.)

Prod data the coordinator read (2026-12-19, prod shpindex DB, `annotations`):
- eli (user d5719d8d…) added highlights with notes on book 8469df4e… on 12-19 at 19:48, 20:09,
  20:10 UTC (one with a note), plus 12-17 21:52 and 23:39. Created and updated within seconds.
- sara (f48c4080…) has NO annotation after 12-17 22:44 UTC on the server. If Sara left notes
  on 12-19 they never reached the server: a second, possibly worse, problem (notes staying
  local). Check both.
- Both phones were seen by the server at ~21:14 UTC 12-19, so Sara's phone is syncing.
  Sara runs TestFlight (latest build 202612192100, 0237); Eli the gate deploy eab2f533.
So Sara's phone should have recorded "Eli added … notes" for book 8469df4e and didn't.

## Do
1. Root-cause with the real pipeline, not by reading alone: the team feed rows
   (`type == "team_annotation"`), `toNoteSignal` (kind/book_id/created_at gates, high-water
   mark + slack), `batch.recordsUpdates` (is the pull that delivers new rows ever an
   "incremental" one, or always snapshot/first?), `teamNoteDrafts` (category enabled,
   `claimUnannounced`), `recordUpdates` (drops books the device "lacks": does book matching by
   server book id actually find a book that is open on both phones?), and the
   UpdateCenterView filter (`entry.kind == .teamAnnotations && localBook(entry) != nil`).
   Write a test that feeds a realistic server team-feed page (copy the wire shape from the
   booksync spec / server code; created_at in the server's real format with microseconds and
   +00:00) through the production path into the update-center store and fails today.
2. Fix it. Keep 0236's rules (no flood on first team pull/join, edits aren't news, own rows
   aren't news).
3. Check whether a note Sara writes on a shared book reaches the server (team visibility /
   share state / push path); if notes can stay local-only, that is a data bug: fix it here
   if it's in the same pipeline, otherwise report it with evidence and stop for the
   coordinator.
4. If any gate can silently drop a signal, add a diagnostics event (the app already sends
   diagnostics to the server) with the reason, so the next miss is visible server-side
   without asking Eli.

## Done when
- A test reproduces the miss through the production path and passes after the fix.
- Report names the root cause with evidence, and states whether Sara's notes reach the server.
