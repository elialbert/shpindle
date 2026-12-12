---
id: 0145
title: Position sync P3 hardening (#101 follow-ups)
owner: claude-sonnet (worker vreader-0145)
depends-on:
branch: task/0145-position-sync-hardening
---

# 0145 — Position sync hardening (#101 deferred P3s)

Sonnet task. **First, verify that each item still exists on origin/main.** Skip any that are already fixed and say so in the report.

1. **Duplicate flush on background:** a position flush runs twice when the app goes to the background. Make it run once.
2. **Partial lookup failures drop books:** when the book lookup fails for some of the books in a batch, the positions for those books are dropped instead of retried. Keep them pending.
3. **Restore ids outlive an account change:** clear them on sign-out or account switch.
4. **Push byte cap:** confirm the 4 MiB cap on position pushes is enforced, so an oversized batch is split or bounded and never sent whole.
5. **Public error text in logs:** don't log raw server error bodies; log status and code only.

## Acceptance
- Each fixed item has a unit test.
- The Fast plan is green via `guirun buildq`.
- No busy loops, stress tools or synthetic CPU load on the shared mini.
