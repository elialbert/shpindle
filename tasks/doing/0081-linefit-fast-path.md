---
id: 0081
title: Keep the fast open path after a typography change (stale line fit)
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: []
branch: task/0081-linefit-fast-path
---

# 0081: Fast open after a typography change

From 0077 (logs/vreader-0077-report.md "Findings (a)") and Eli's slow-open trace (logs/phone-perf-2026-12-09.md): the remembered line fit (`readerLineFit.<fingerprintKey>` / global `readerLineFit`) is tied to the typography it was measured under. After a font/size/spacing change the seeded fit is wrong, so the open falls to `restoreSlowly` (line fit measured → insets changed → restoreGo, ~1.2 s+ on the phone).

## Scope
- Confirm by trace/test that a typography change since the last fit sends the next open down the slow path.
- Fix so the open stays on the 0058 fast path: e.g. key the remembered fit by the full typography fingerprint (and keep entries for recent fingerprints), and/or compute the fit for the new typography before/at open without a second restore. Measure once the first page is up and nudge only if it differs, without a visible jump or stale page.
- Respect the 0058 fast-path contract and 0077's snapshot (snapshot key already includes typography).
- No regression to line fit correctness (no clipped/partial last line) after font change or rotation.

## Gates
- Unit tests for fit keying/invalidation.
- UI/perf test: change font size, close, reopen → fast path taken (ReaderRender marks), no extra restoreGo.
- PERF: scripts/perf-run.sh before/after, plus a "reopen after font change" scenario if feasible.
- Fast plan green; Air build green.
