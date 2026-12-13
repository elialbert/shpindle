---
id: "0185"
title: Find and cut the WebKit gap between webView.load() and provisional navigation
owner: claude opus worker vreader-0185 (coordinator t1b)
depends-on: "0177"
branch: task/0185-webkit-load-gap
---
# 0185: the 1.3-1.6 s WebKit gap on every EPUB open

## Why
0177 (logs/vreader-0177-report.md, Follow-up 1) measured 85-90% of navigator -> first
location (1.3-1.6 s on the sim) between `EPUBReflowableSpreadView.loadSpread()` calling
`webView.load()` and WebKit's `didStartProvisionalNavigation`. It happens on every open
(process-cold, same-book, different-book) and for a 3.7 KB book as much as a 7.6 MB one.
Serving the document takes 1-4 ms. Positions are only ~10 ms.

## Scope
1. Root-cause first: use the 0177 OpenBenchmark marks (`SHPINDLE_PERF_LOG`) plus an
   Instruments/os_signpost trace, on the sim and if possible on device, to attribute the gap
   (WebContent process launch, WKWebViewConfiguration/process pool, custom URL scheme handler
   registration, user scripts injection, main-thread blocking, etc.).
2. Fix the dominant cause (e.g. pre-warm a WKWebView / shared process pool at app launch or
   when the library appears, reuse configuration, move blocking work off the main thread).
3. No change to positions, page numbers, saved locations or 0173 content-anchor behaviour.

## Gates
- `scripts/perf-run.sh` before/after, PERF_RUNS >= 5, cold and warm reopen, large and small
  fixture; report the phase breakdown from `perf-summary.py`.
- Fast plan green, ReaderIntegration green.
- If the root cause isn't fixable cheaply, report the attribution and stop with a
  Follow-up candidates table instead of a speculative fix.
- Phone check written for Eli.
