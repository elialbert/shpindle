---
id: "0195"
title: Drain the prewarmed EPUB web-view pool outside the library and measure it on device
owner: claude-opus (worker vreader-0195)
depends-on: "0185"
branch: task/0195-prewarm-pool-drain
---
# 0195: prewarm pool follow-ups (from PR #193 review)

## Why
0185 (PR #193, logs/0185-report.md) added `EPUBWebViewPool`: up to 2 idle prewarmed
`WKWebView`s (2 WebContent processes) kept while the library holds an EPUB. The agy review
noted (P3) that they stay resident while a PDF is open and while the app is in the
background, and the report could not measure the gain on a device.

## Scope
1. Drain the pool when a PDF reader opens and on `didEnterBackground`; refill on return to
   the library (reuse the existing deferred refill) and on foreground if the library is
   showing. Keep the launch path unchanged.
2. Measure open time on Eli's phone (OpenBenchmark marks / os_log) with and without the pool,
   and note the resident memory of the idle processes. Report numbers; don't tune further
   unless the device shows a regression.

## Gates
- Unit tests for drain on PDF open / background and refill on return (Fast).
- ReaderIntegration green.
- Report with device numbers or a clear note why they're missing.
