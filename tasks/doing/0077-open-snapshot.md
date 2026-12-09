---
id: 0077
title: Instant book open part 2 — last-page snapshot + Readium open sleeps
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: 0058
branch: task/0077-open-snapshot
---

# 0077 Instant open part 2

## Why
0058 (#62) made warm opens take a fast path (warm median tap→saved page ≈ 4.3 s on the sim under load). Two known remaining costs, deferred as "part 2":
1. **Last-page snapshot:** the user stares at a blank/loading reader while Readium loads. Show a snapshot image of the page they left (captured when the reader closes/backgrounds) immediately on open, and cross-fade to the live page once 0058's "page is ready with ink" signal fires. Must never show a snapshot that doesn't match (different book, font/size/theme/line-spacing/orientation/size class changed) — key it on those.
2. **Readium 0.2 s + 0.3 s sleeps** on the open path inside the Readium navigator. Find them (grep the Readium package checkout in DerivedData/SourcePackages for asyncAfter / Task.sleep on the EPUB open/spread-load path), measure their share of open time, and remove them only if it can be done without forking Readium (config, public API, or our own code path). If it needs a fork, don't fork: add a precise entry (file:line, what, expected saving) to READIUM-PATCHES.md (factory repo — just put the text in the report) and stop.

## Scope
- Snapshot store: per book, small (downscaled JPEG/HEIC, ≤ ~300 KB), in Caches, evicted with the book; capture on reader disappear + app background; no capture while a modal/settings sheet covers the page.
- Display: snapshot under/instead of the loading state; removed on ready or on the 0058 fallback timeout; VoiceOver must not read the snapshot (accessibilityHidden), and taps during the snapshot do nothing harmful.
- ReaderRender/perf: report tap→first-pixel (snapshot) and tap→live page, before/after, using scripts/perf-run.sh.

## Gates
- Unit tests for the snapshot key/invalidation; UI test: open → close → reopen shows the snapshot then the live page at the same position.
- Fast plan green; ReadiumEPUBReopenPageTests green; ReaderRenderOpenTests run (report numbers).
