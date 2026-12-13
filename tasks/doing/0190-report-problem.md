---
id: 0190
title: "Report a problem" — one tap sends note + context + recent logs
owner: claude (worker vreader-0190)
depends-on: [0188]
branch: task/0190-report-problem
---
## Why
Eli 2026-12-12: stop routing information through Eli by hand. He, and soon his
wife, should be able to flag a problem in one tap without retelling the context.
## Scope
- A reader-menu item and Settings → About "Report a problem" open a sheet with
  a free-text note. On send, it uploads a `kind:"report"` batch containing the
  note, book id/title, locator, build, device and the last ~500 log and perf
  lines. Use the 0188 uploader; a server change may be needed to accept the
  kind (tiny companion PR).
- Show "Sent" or a clear error. Queue it if offline.
- The coordinator gets a `scripts/diagnostics-dump.sh <user> --kind report`.
## Gates
Fast tests; UI test that the sheet sends; sim run against dev.
