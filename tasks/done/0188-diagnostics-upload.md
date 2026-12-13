---
id: 0188
title: Upload perf + app logs to shpindex when the server allows it
owner: claude-sonnet (worker vreader-0188)
depends-on: [booksync-45 on prod]
branch: task/0188-diagnostics-upload
---

## Why
Eli (2026-12-12): "we control both sides of this app/backend. i'm not copy pasting
anything. just set up telemetry from only my account, to shpindex, with full
performance logging." Server side is shpindex task 45 (`POST /v1/diagnostics`,
per-user `diagnostics_upload` flag, allow-list on the server).

## Scope (app)
- Read the server's `diagnostics_upload` flag from the existing authenticated
  response. Upload nothing unless it is true, or when no server is configured.
- Sources: `ReaderPerformance` (what "Copy performance log" exports) and
  `DiagnosticsLogStore` (what "Copy Logs" exports). Keep a per-kind cursor, so
  each line is sent once. Send batches with a monotonically increasing
  `batch_seq` and a stable `device_id` (identifierForVendor, or a generated
  UUID kept in UserDefaults).
- **When:** on going to the background (wrap it in
  `beginBackgroundTask`), on coming to the foreground, and every ~5 min while
  the app is active. Use only a background queue and the existing sync
  URLSession, so there is no work on the main thread and reading performance
  doesn't regress. This must not interfere with the OpenBenchmark measurements.
- **Offline:** keep pending lines, capped at ~2 MB per kind (drop the oldest),
  and retry with backoff. Back off on 403/429 too.
- **Full performance logging:** make sure every existing perf mark goes into
  the exported buffer when uploads are on: open, chapter turn, page turn,
  selection menu, the 0177 trace marks. If the ring buffer is small, enlarge it
  or flush before it wraps.
- Settings → About: one line showing "Diagnostics: sending to <host> (last
  sent hh:mm)" or "off". Keep the copy buttons.
- Don't add book text or selection text to log lines. Titles and ids are fine.

## Gates
- Fast tests: uploader unit tests with a stubbed URLSession, for the cursor,
  batching, cap and flag-off cases.
- ReaderRender + RI on the branch.
- Report one sim run against dev (8028) with the dev user allow-listed. Show
  that the rows landed (`scripts/diagnostics-dump.sh` on dev).
