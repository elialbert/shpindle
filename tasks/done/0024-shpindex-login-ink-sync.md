---
id: 0024
title: Sign in to a shpindex server and run ink sync in the app lifecycle
owner: codex
depends-on: shpindle/0023
spec: shpindex docs/specs/sync-protocol.md §3.2 (native app flow), §3.4 (devices), §7.2–§7.4 (pull/push/teammate feed, as already implemented by ShpindexInkSyncClient), §15 (error model), §16 (client obligations)
branch: task/0024-shpindex-login
---

# 0024 — shpindex sign-in + ink sync wiring

0023 shipped `ShpindexInkSyncClient` (pull, push, teammate feed, epoch and
tenant recovery) but nothing in the app constructs or runs it, so ink is
local-only on the phone (0023 review finding #3, deferred to this task).
This task adds an account and runs the ink sync cycle. It does **not** add
book, position or library sync (later tasks).

## Wanted

1. **Account settings screen** (reachable from the existing settings UI):
   - Fields: server URL (https; default empty), username, password.
   - `GET /v1/server` first: show the server name; refuse with a clear
     message if `sync_protocol` is incompatible.
   - `POST /v1/auth/login` with device info (`platform: "ios"`, device name
     from `UIDevice`, `client_version` from the bundle). Reuse a stored
     `device_id` for the same server + user (§3.2 step 2).
   - Store the token in the **Keychain**, keyed by server URL + user id
     (never UserDefaults, never logged). Persist server URL, user id,
     username and device id (non-secret) in app settings.
   - Signed-in state shows server, username, last sync time and last error,
     plus **Sync now** and **Sign out** (`POST /v1/auth/logout`, then delete
     the Keychain item; keep local ink).
   - Map 401 / 403 / 429 / network errors to short user-facing messages.
2. **Ink sync lifecycle**, owned by one small coordinator object (actor or
   `@MainActor` class) injected via the environment:
   - Build `ShpindexInkSyncClient` from the stored account; none when signed out.
   - Run `syncAll()` on app launch and on scene become-active, on **Sync
     now**, and debounced (~3 s) after local ink edits (stroke end, erase,
     undo). Never run two cycles at once (coalesce into one follow-up run).
   - On `401 invalid_token` / `token_revoked`: stop syncing, keep local
     data, show "signed out, please sign in again" in the account screen
     (§3.2 step 4). Back off on network errors; no tight retry loops.
   - After a pull that touches the open book, the reader's ink overlay
     refreshes without reopening the book.
3. **No regressions** for signed-out users: the app behaves exactly as now,
   and no network calls are made.

## Out of scope

Book upload/download, positions, library listing, background refresh
(BGTaskScheduler), multiple accounts.

## Tests

- Unit tests with a fake `ShpindexHTTPTransport`: server check + login
  stores the token in a Keychain abstraction (use an in-memory fake in
  tests); logout deletes it; the 401 path stops sync and flags re-login;
  the coordinator coalesces concurrent triggers and debounces edit triggers.
- Existing ink suites stay green.

## Manual check (coordinator, on the phone)

Sign in to the owner's server, draw on a page, confirm it appears in the
server's ink feed; erase, and confirm the tombstone syncs.
