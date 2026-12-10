---
id: 0107
title: Honour device-library intents from Shpindex (push/evict books)
owner: claude-opus-5-5 (worker vreader-0107)
depends-on: 0105
branch: task/0107-device-library
---

# 0107 — Honour device-library intents ("push these 9 books to my phone")

The server side already exists in Shpindex: spec §21 "Agent-managed device library" in `docs/specs/sync-protocol.md` of the shpindex repo (elialbert/shpindex). Read §21 in full, plus the endpoint sections it references (search the spec for `/library/desired`), before you write any code. The app has no client code for this yet.

## Wanted
1. **Capability.** Advertise `device_library_management` for this device, in the way the spec says, but only once everything below is implemented.
2. **Fetch.** On app open and on foreground (the same points where the existing Shpindex sync runs; reuse its scheduling and auth), fetch the desired state from `GET /v1/devices/{device_id}/library/desired`.
   - Page with `page_token`. Use `since_rev` for incremental fetches and persist the high-water mark.
   - Handle a reset or epoch exactly as the spec says.
3. **Pinned books.** Download any book pinned for this device that is missing locally, using the existing book download path. Verify `file_sha256`.
4. **Evicted books.** Remove the local file of any evicted book. Keep its annotations, positions and library entry, as §21.6 requires, so the book shows as not-downloaded and can be fetched again.
   - Never evict a book that is open in the reader. Defer it to the next pass.
5. **Report.** POST results to `…/library/report` with the outcome and reason codes from the spec, including failures (no space, download error, checksum mismatch).
   - Make reports idempotent, using `observation_seq` as the spec says.
6. **Logging.** Write concise "Device library: …" lines to the in-app log, so they show up in Copy Logs (fetched N intents, downloaded, evicted, reported, failures).
7. **Pinning by hand.** Add a short `docs/` note on how Eli pins books with a plain HTTP call (curl example against the Shpindex API using his token). The UI for this comes later; do not build one now.

## Constraints
- Follow the spec. If the spec is ambiguous or seems wrong, choose the conservative behaviour, list it in the report, and do not change the server.
- Never delete annotations, positions or library rows on eviction.
- Do not change the position or annotation sync behaviour. You may share the sync scheduling.
- Downloads run in the background and must not block the UI. A failed download must not loop: back off, and report the failure.

## Gates
- The Fast test plan passes (re-run it after any rebase). `--plan ReaderRender` passes.
- Unit tests with a stubbed API for:
  - paging and `since_rev`;
  - reset or epoch handling;
  - pinning a missing book (downloads it and reports);
  - pinning a present book (no download, reports present);
  - evicting (file removed, annotations and positions kept, reports);
  - an evict while the book is open (deferred);
  - a checksum mismatch;
  - a download failure with backoff;
  - an idempotent report.
- If you can reach a local Shpindex, run an end-to-end check against it. If not, say so.

## Report
- Changes, with one line per item above.
- Your spec interpretation calls.
- The tests.
- Phone-check steps for Eli, including the curl calls to pin and evict.
