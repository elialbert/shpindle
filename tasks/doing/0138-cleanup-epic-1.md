---
id: 0138
title: Cleanup epic 1 — dead code and stale leftovers
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0138-cleanup-epic-1
---

# 0138 — Cleanup epic, part 1: dead code and stale leftovers

Owner: Sonnet. Eli 2026-12-06: "launch a 'cleanup the code' epic". No behaviour changes except where noted.
Verify each item is still present on main first; skip (and list in the report) any already gone.

## Remove dead code
- Unreachable Kindle `.restore` path + `KindleMetadataExtractor` usage in `BookImporter`.
- Unused ZIP extraction helpers in `vreaderTests/Helpers/ZIPWriter.swift`; orphaned backup fixture still bundled in the test target.
- `AppConfiguration.apiBaseURL` if unused.
- `vreader-debug://highlight` / `.debugBridgeHighlightCommand` (no observer).
- Stale v3 locate-bloom comments (`DebugSnapshot.swift` ~195, `RealDebugBridgeContext+Snapshot.swift` ~40-62).
- `CalibrationTarget` if it has no production callers.
- Dev docs that describe removed features (WebDAV, Kindle restore): delete or update.

## Small fixes
- One-time migration on launch that deletes old WebDAV Keychain/UserDefaults entries.
- "Logs Copied" confirmation resets after ~2s.
- `NSAllowsArbitraryLoads`: remove it if nothing needs it (shpindex is HTTPS); if something does, scope it with an exception domain and add a comment saying why.
- Any `tasks/doing/` files on main for tasks that are long finished (e.g. 0048): move them to `tasks/done/`.

## Stale tests
- ReaderNavigationTests / LibraryPopulatedTests failures recorded as "failing on main": re-run each. Fix it if the test is still meaningful, otherwise delete it with a one-line reason in the report.

## Acceptance
- Fast plan green via `guirun buildq`; the ReaderRender plan green too if any reader file is touched.
- NO busy loops or synthetic CPU load.
- The report lists each item as done, already gone, or kept (with the reason).
- Keep the PR reviewable (aim for < ~600 changed lines excluding deletions); if it grows, stop and report what's left for part 2.
