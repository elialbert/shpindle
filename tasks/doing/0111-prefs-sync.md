---
id: 0111
title: Sync user preferences with shpindex (app side)
owner: claude-opus (worker vreader-0111)
depends-on: shpindex #43 (spec §23, deployed)
branch: task/0111-prefs-sync
---

# 0111 Preferences sync: app

shpindex now stores per-user prefs: spec `docs/specs/sync-protocol.md` §23 in elialbert/shpindex, with `GET`/`PATCH /v1/prefs` and the `pref` change type in `/v1/sync/changes`. Implement the client side.

## Owner decisions (2026-12-10)
- Per person only.
- Size/layout keys (font size, margins, line/paragraph spacing, layout/scroll mode, ...) are scoped per device type. `device_type` comes from `UIDevice.current.userInterfaceIdiom`: `.phone` → `phone`, `.pad` → `tablet` (Mac Catalyst/visionOS → `tablet`). Everything else is `global`.
- Never sync keep-awake or brightness; they stay local.
- Apply pulled prefs on the **next book open or app foreground**, never mid-read (no reflow under the reader).

## Work
1. Map every user pref (reader display, TTS, gestures, library sort/filter, auto-download, teammate-highlight toggle, time-left toggle, etc.) to §23 dotted keys, using the spec's recommended names where it gives them. List the mapping in the report.
2. Push local changes through `PATCH`: debounced and batched, with per-key `base_rev`, and 409 handling per §23 (server wins unless the local edit is newer per the spec's rule).
3. Pull through the existing changes-feed pass, plus a `GET /v1/prefs` full fetch on first sign-in on a new device. On a fresh install the server values win; when the server has nothing, upload the local values.
4. Stage pulled values and apply them at the next open/foreground.
5. A Settings toggle "Sync settings", on by default when signed in to shpindex.

## Tests / gates
- Unit tests: key mapping round-trip; device-type scoping; stage-then-apply (nothing applied while a book is open); 409 handling; never-sync keys never sent.
- e2e against the dev shpindex: `https://eli-desktop.horse-dab.ts.net:8447`, users e2e-a/e2e-b. The coordinator provides the credentials out of band; never commit them.
- Screenshot of the Settings toggle.
- Use xcodegen for new files.
