---
id: 0016
title: Teammate presence - progress marker, page indicator, shaded highlights
owner: claude-sonnet-5-5 (worker vreader-0016)
depends-on: booksync 0014 and 0015 (teams, teammate read endpoints); vreader client-side sync (not built yet); 0014 (highlights/notes UI must be settled)
spec: https://github.com/elialbert/booksync/blob/main/docs/specs/sync-protocol.md (team sections added by booksync task 0014)
branch: task/0016-teammate-presence
---

# 0016 — Teammate presence in the reader

**Blocked.** Do not start until booksync 0015 is merged, the vreader sync
client exists.

## Product decisions (owner, 2026-12-06)

On a booksync team (shared library, own notes/positions), by default each
member sees the others' positions and annotations, read-only.

## Wanted

1. **Progress bar marker.** On the reader's progress slider (task 0002/0013),
   a small overlay marker per teammate showing their initial (e.g. "S"), at
   their `total_progression`. You can see she is about 10 pages ahead. Markers
   that would overlap stack or collapse (pick the simpler; owner may flip).
2. **Same-page indicator.** When you reach the page a teammate is on, a small
   indicator or highlight shows she is on this page.
3. **Teammate annotations.** Teammates' highlights and notes render in a
   slightly different shade from your own, with a small initial badge. They
   are read-only: no edit/delete menu, and they never enter your own sync feed
   or local store as your rows.
4. Data from the booksync teammate endpoints (`GET /v1/team`,
   `/v1/books/{id}/team/positions`, `/v1/books/{id}/team/annotations`),
   refreshed on book open and on the sync cadence. Offline: show last known,
   no error UI. Solo user (no team): nothing renders.
5. A local "Show teammate presence" setting, default **on** (owner-may-flip).
   It only controls what this device displays. Outgoing sharing is the
   server's per-user `share_with_team` flag, which this task doesn't touch.

## UI direction

No committed design depicts these markers. The archived design-only rule does
not apply (see AGENTS.md), so follow Eli's description: an initial-letter
marker on the progress slider at the teammate's position, a small indicator on
the page they're on, and teammate highlights and notes in a slightly different
shade with a small initial badge. Reuse the existing slider and highlight
styles. Take the per-teammate colour from the server's colour slot (see the
booksync spec section added by booksync 0014) and fall back to a fixed
secondary shade.

## Done when

Unit tests for marker placement and same-page detection. Tests also prove:
- teammate annotations can't be edited or deleted, and never enter the user's
  own sync rows or upload queue;
- offline, the last cached presence shows with no error UI;
- a solo user (no team) sees nothing;
- turning "Show teammate presence" off hides all three features.
Simulator checks against a two-user fixture server, with screenshot paths in
the report.
