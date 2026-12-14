---
id: 0220
title: Team presence badges stale or missing on the progress bar
owner: unassigned (Opus: root cause unknown, cache/refresh timing)
depends-on: none
branch: task/220-team-presence-stale
---

# 0220 Team presence badges are stale or missing

## Symptom (Eli, 2026-12-14)
"she doesnt see my E badge in the reading progress bar at all, and her S hasnt moved for me in 2 days."
Book: *The Broken Earth (Book 1-3)*, book_id `8469df4e-6c96-4568-a453-627d362fa040`, both on
app 3.72.0.

## Server is correct (coordinator, prod, 2026-12-14 ~23:00 UTC)
`book_team_positions` run as each user on prod:
- as **eli** → sara at total 0.4548 (`c02_chapter009.xhtml`, "8: you've been warned"),
  `updated_at` 2026-12-14T20:03:30Z.
- as **sara** → eli at total 0.4257 (`c02_chapter007.xhtml`), `updated_at` 2026-12-12T12:14:05Z.
- Same `file_sha256` (423a5123…) for both. Both users have `share_with_team = true` and are in the
  same tenant. `/team/changes` returns position changes for both (eli 5 changes, sara 15, head 1556).
So Eli's app is showing an S that is 2+ days old, and Sara's app shows no E at all, even though
the server returns both. This is a client bug.

Side note: eli's own Broken Earth position on the server hasn't changed since 12-12 12:14, though
his phone was seen today. Check whether that's because he hasn't read it since, or because his
pushes stopped. If they stopped, that's in scope here.

## Work
1. Trace the badge from the server through `TeamPresenceController` (and the `/team/changes`
   cursor handling) to the progress-bar overlay. Find where it's lost or stale. Candidates: the
   presence cache is never refreshed after the first fetch (only on cold open?), the
   `/team/changes` cursor skips position changes, the per-book fetch is gated on a condition
   that's false for Sara (e.g. the local book isn't linked to the server book_id, the file hash
   doesn't match, or a teammate within X% of you is hidden), or the roster lookup by user_id fails.
   Prove it with a test against fake-server fixtures shaped like the payloads above.
2. Fix it so that opening the book, returning to the foreground, and periodically while reading
   (a cheap interval, e.g. 60s, only while the reader is visible) show the teammate's current
   server position.
3. Phone check after deploy: Eli's phone shows S at ~45% in Broken Earth.

## Done when
- Tests cover a stale cache being refreshed, a teammate who appears after the first fetch, and
  the cursor path.
- Self-review edge cases: teammate with no position yet, teammate on a different file hash,
  relaunch, offline (keep the last known badge, don't clear it).
