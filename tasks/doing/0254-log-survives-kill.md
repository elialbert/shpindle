---
id: 0254
title: Keep the last minutes of app log through a force-kill
owner: claude (sonnet worker, vreader-0254)
depends-on: []
branch: task/0254-log-survives-kill
---

# 0254 Keep the last minutes of app log through a force-kill

## Why
Eli 12-28: the app froze after he added a note and he force-restarted it. The note reached the server (highlight 02:37:28 UTC, note text 02:37:42), but the last uploaded log line was 02:35:01. `OSLogDiagnosticsSource` reads only the current process (`OSLogStore(.currentProcessIdentifier)`) and the uploader runs every 300 s, so the minutes before a hang or kill, the ones that matter, are lost. Eli 12-29: "ok" to filing this.

## Do
1. Keep a small rolling on-disk tail of the app's own diagnostics log lines (e.g. last ~2000 lines or ~10 minutes, bounded bytes), written off the main thread, cheaply (append + occasional trim; no per-line fsync storm). Fed from what the app already logs (the `Logger` lines the uploader sends), not a second logging system.
2. On the next launch, if the previous run's tail has lines that were never uploaded, upload them as `kind: "log"` with their original `ts`, marked so they read as the previous run (e.g. a first line `previous-run tail pid=<old> lastTs=<ts> cleanExit=<bool>`). Don't upload lines twice (track the last uploaded ts / batch_seq per run). Respect the existing diagnostics opt-in (`diagnostics_upload`), redaction, batch and rate limits.
3. Record a clean exit (background/terminate) vs. not, so a hang/kill shows as `cleanExit=false`.
4. A watchdog line would help: if the main thread is blocked > 2 s, a background thread writes `main-hang start` (and `main-hang end ms=<n>` if it recovers) straight to the tail file, so a freeze shows in the next launch's upload even without MetricKit. Keep it cheap (one timer, no stack capture).
5. No UI change.

## Done when
- Unit tests: tail bounded; lines after the last upload are sent once on the next launch; nothing sent when diagnostics upload is off; clean vs. unclean exit recorded; watchdog writes on a forced main-thread block.
- Fast suite passes. PERF: page turn timings main vs branch (2 runs each) show no regression.
