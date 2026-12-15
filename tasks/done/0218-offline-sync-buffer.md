---
id: 0218
title: Buffer sync when Shpindex is unreachable, flush on next open
owner: claude-opus-5.5 worker, worktree vreader-0218 (coordinator t1d)
depends-on: none
branch: task/0218-offline-sync-buffer
---

# 0218 Buffer sync when the server is unreachable; flush on next open

## Why (Eli, 2026-12-14)
"we can add a feature to buffer and update at next open if timeout." Sara's phone syncs in
bursts (prod: pushes on 12-11 and 12-12, then nothing until 12-14 19:00 UTC). The server is
reachable only over Tailscale (`eli-desktop.horse-dab.ts.net`, tailnet only), so if the phone is
off the tailnet, or Tailscale on iOS is still waking up, requests time out. Her phone has never
sent diagnostics, so we can't see client-side failures.

## What exists
Positions are already queued locally (`PersistenceActor+ShpindexPosition.swift`:
`claimPositionOpsForPush`, `applyPositionPushApplied/Conflict`). Prefs
(`ShpindexPrefsSync.pushPending`) and device library (`ShpindexDeviceLibraryPass.flushOutbox`)
have their own outboxes. Start by tracing what happens to each on a timeout or no-route error.

## Work
1. **Prove the failure mode with tests:** for positions, annotations/ink, prefs and
   device-library ops, simulate a request timeout and a connection failure (server unreachable).
   Check: are the ops kept (not dropped, not left "claimed" forever), and does a later pass send
   them? Fix whatever is lost or stuck.
2. **Retry triggers:** pending ops flush on app launch, on return to the foreground, and when
   `NWPathMonitor` reports the network is back (Tailscale coming up counts as a path change).
   Use backoff while the server stays unreachable; no tight loops; no battery drain in the
   background.
3. **Timeouts:** use a short request timeout for sync (e.g. 10–15s, not URLSession's 60s
   default) so an unreachable server fails fast instead of blocking the reader or the next pass.
   Use one timeout everywhere.
4. **Ordering and conflicts:** a position buffered offline must not overwrite a newer server
   position from another device on flush. Follow the spec's rev/conflict rules
   (booksync `docs/specs/sync-protocol.md`), with a test.
5. **Small status line:** in Settings → Sync (or the existing sync status place), show
   "N changes waiting to sync · last synced <time>" when ops are pending. No alerts or modals.
   Owner-may-flip default.
6. **Diagnostics:** find out why Sara's phone has never uploaded diagnostics (prod
   `diagnostics` has 6.6k rows for eli, 0 for sara) and say why in the report. If it's a
   per-user/debug-build gate, log a sync-failure line (reason, pending count) through the normal
   path so we can see it on any account. Don't add a new upload channel.

## Done when
- Tests cover timeout and unreachable cases for each outbox, plus flush on launch, foreground and
  path change, plus the stale-offline-position conflict.
- Self-review edge cases: app killed while ops are pending, relaunch, locked phone, sign-out with
  pending ops, a book deleted while its position is pending.
- Reader never blocks on a sync request.
