---
id: 0219
title: In-app notification center for sync updates
owner: claude-sonnet (worker vreader-0219)
depends-on: 0218 (status/pending counts; can start UI in parallel)
branch: task/0219-update-center
---

# 0219 Notification center for updates

## Why (Eli, 2026-12-14)
"a second task would be a notification center for updates." Two readers (Eli, Sara) share one
Shpindex tenant. Today nothing in the app tells you what changed or whether your changes went up.

## Scope (coordinator defaults, owner-may-flip)
An **in-app** list (a bell/inbox entry point in the library toolbar, with an unread badge),
not iOS push notifications. Entries come from things the app already learns during sync:
- New books in the shared library (from `/v1/team/changes` or library pulls): "Eli added *The Witch*".
- Your reading position or highlights moved forward from another device: "Position updated from Web".
- Sync problems: "3 changes waiting, server unreachable since 14:02", which clears itself once
  0218's flush succeeds.
- A finished book is shown once ("Sara finished *X*") only if team presence already exposes it;
  don't add server fields for it.

## Work
1. Local store for entries (SwiftData, migration as needed; cap at ~200, drop older than 30 days).
   Dedupe: one entry per book per kind per sync pass, never one per page turn.
2. Hook entries into the existing pull/apply paths. No new server endpoints; if something
   needs one, stop and say so in the report.
3. UI: list grouped by day, tap a book entry to open it, "mark all read", unread badge. Dark
   mode, Dynamic Type, VoiceOver labels.
4. Settings toggle per category (shared books / my devices / sync problems), all on by default.

## Done when
- Unit tests for entry creation and dedupe from pull fixtures (fake server), and for the
  prune/cap.
- Self-review edge cases: first sync on a new device (don't flood with 800 "added" entries:
  baseline silently), sign-out/sign-in, relaunch, book deleted after an entry points to it.
