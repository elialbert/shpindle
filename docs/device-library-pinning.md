# Pinning and evicting books on the phone by hand

Shpindle honours Shpindex device-library intents (sync-protocol.md §21, task
0107). You set what the phone should hold on the server; the phone acts on it the
next time the app opens or comes to the foreground, after its normal sync. There is
no in-app UI for this yet.

- `pinned`: keep the book's EPUB on the phone; download it if missing.
- `evicted`: remove the phone's copy of the file. Highlights, notes, bookmarks,
  ink, reading position and the library entry all stay. The book shows as missing
  its file and can be downloaded again from the Shpindex library sheet (or pinned).
- `null`: stop managing the book. Nothing is downloaded or removed.

**A pin wins over deleting the book on the phone.** Deleting a pinned book in the
app's library does not change the server intent (the app does not send manual
intents yet), so the next launch or foreground downloads it again. To keep it off
the phone, set the intent to `evicted` (or `null`, then delete it) first.

An open book is never evicted: the phone reports `skipped/book_in_use` and tries
again on the next foreground. A book with highlights, notes or a position that
have not reached the server yet is skipped as `skipped/unsynced_data`.

## 1. One-time setup

The phone must have opened the app (signed in) once with this build, so it has
told the server it supports device-library management. Until then, setting an
intent returns `409 device_library_unsupported`.

You need a token that can write intents: an **agent** token, or a **device**
token. A legacy `api` token is read-only here.

```sh
export SHPINDEX=https://your-shpindex.example   # your server
export TOKEN=bks_...                             # agent token (keep it out of shell history)
```

Create an agent token in the Shpindex web UI (Settings, tokens, agent), or with a
device token from a login:

```sh
# A login creates a device row named "curl"; revoke it later in the web UI.
DEVICE_TOKEN=$(curl -s "$SHPINDEX/v1/auth/login" -H 'Content-Type: application/json' \
  -d '{"username":"eli","password":"…","device":{"id":null,"name":"curl","platform":"other","client_version":"curl"}}' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')
curl -s "$SHPINDEX/v1/tokens" -H "Authorization: Bearer $DEVICE_TOKEN" \
  -H 'Content-Type: application/json' -d '{"kind":"agent","name":"pinning by hand"}'
# The "token" field in the response is shown once.
```

## 2. Find the phone and the books

```sh
# Your devices; the phone has "platform": "ios" and, once it has reported,
# "library_management": {"supported": true, ...}.
curl -s "$SHPINDEX/v1/devices" -H "Authorization: Bearer $TOKEN"
export PHONE=5f0c...   # the phone's device id

# Book ids: search the library.
curl -s "$SHPINDEX/v1/books?q=le+guin&limit=20" -H "Authorization: Bearer $TOKEN"
```

## 3. Read the current state

Writes need the `epoch` and `tenant_id` of a completed library read:

```sh
curl -s "$SHPINDEX/v1/devices/$PHONE/library?limit=100" -H "Authorization: Bearer $TOKEN"
# -> {"device_id": ..., "tenant_id": "9f1a...", "epoch": "k3J9", "head_rev": ..., "items": [...]}
```

Each item shows `desired` (the intent) and `on_device` (the phone's last report).

## 4. Pin, evict or clear

Up to 100 books per request. Every item needs a fresh UUID `op_id`
(`uuidgen | tr A-Z a-z`); reuse an `op_id` only to retry the exact same request.

```sh
curl -s "$SHPINDEX/v1/devices/$PHONE/library/desired" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{
    "epoch": "k3J9", "tenant_id": "9f1a...",
    "items": [
      {"op_id": "'"$(uuidgen | tr A-Z a-z)"'", "book_id": "8c1d...", "desired_state": "pinned"},
      {"op_id": "'"$(uuidgen | tr A-Z a-z)"'", "book_id": "b77e...", "desired_state": "evicted"},
      {"op_id": "'"$(uuidgen | tr A-Z a-z)"'", "book_id": "c88f...", "desired_state": null}
    ]
  }'
```

Add `"base_rev": N` to an item to change it only if its current revision is still
`N` (a `conflict` result otherwise). A `410 cursor_expired` means the epoch or
tenant changed: read the library again and retry with the new values.

## 5. Check the outcome

Open the app on the phone (or bring it to the foreground). Then:

```sh
curl -s "$SHPINDEX/v1/devices/$PHONE/library?limit=100" -H "Authorization: Bearer $TOKEN"
curl -s "$SHPINDEX/v1/devices/$PHONE/library/activity?limit=20" -H "Authorization: Bearer $TOKEN"
```

An intent is done when `on_device.desired_rev` equals `desired.rev` with outcome
`downloaded`/`observed` (pinned, `present: true`) or `evicted`/`observed`
(evicted, `present: false`). `failed` and `skipped` carry a reason code:
`network_error`, `storage_full`, `checksum_mismatch`, `book_removed`,
`file_unavailable`, `io_error`, `local_only`, `unsynced_data`, `book_in_use`,
`intent_changed`. A failed download is retried on a later foreground, with a
growing delay (1 minute, doubling, at most 6 hours) for the same intent revision.

On the phone, Settings → Copy Logs shows `Device library: …` lines for each pass.
