---
id: 0180
title: Record reading sessions and reading status, push to shpindex (§24)
owner: unassigned (coordinator plans)
depends-on: shpindex task 42 merged and deployed to prod
spec: shpindex docs/specs/sync-protocol.md §24
branch: task/0180-reading-sessions
---

# 0180 — reading sessions + status (app → shpindex)

Eli, 2026-12-12: Sara wants stats on her own reading, served by the shpindex
API (her own client consumes it). Shpindle's job is only to **send the data**;
no stats screen in the app.

## What to build

1. **Session recorder.** A session opens when a book is on screen in the
   reader and the app is foreground; it closes on background, leaving the
   reader, or after 5 idle minutes (no page turn / scroll / tap; read-aloud
   playing counts as active). Drop sessions under 60 s (owner-may-flip).
   Record `client_started_at`, `duration_s` (active time only),
   `start_progression`, `end_progression`, `pages` (per §24's definition;
   real pages for PDFs).
2. **Offline queue.** Sessions persist locally and push as `type: "session"`
   ops through the existing sync push path with a client UUID, so retries
   and force-quits never lose or double-count one. A session open at
   force-quit is closed on next launch using its last activity time.
3. **Reading status.** Set `status = reading` and `started_at` the first time
   a book is opened (if status is null or `want`). When progression passes
   ~98%, offer a non-modal "Mark as finished?" that sets `finished` +
   `finished_at`. A status picker (want / reading / finished / did not finish)
   on the book's detail/info screen. Rating is optional, not required here.
4. **Diagnostics:** session open/close/push lines in Copy Logs.

## Acceptance

- Unit tests for the idle/foreground state machine, the force-quit recovery,
  and the offline queue replay.
- On the phone: read for a few minutes, background, reopen, read more →
  shpindex `GET /v1/sessions` shows the sessions with sane durations and
  progressions; airplane-mode reading pushes once back online.
- No measurable effect on page-turn or open latency (the recorder must not
  touch the reading path synchronously).
