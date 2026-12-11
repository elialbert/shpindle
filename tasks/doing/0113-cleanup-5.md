---
id: 0113
title: Cleanup 5 — stale docs, small P3s from #114–#116, pbxproj regen
owner: claude-sonnet (worker vreader-0113)
depends-on:
branch: task/0113-cleanup-5
---

# 0113 — Cleanup epic, slice 5

Small, low-risk leftovers from earlier reviews (factory NOTES). Each item is independent. If one turns out bigger than ~1 hour, skip it and list it in the report.

## Wanted
1. **Stale docs:** remove or rewrite mentions of removed features (WebDAV, TXT/Markdown, Android port, Kindle-in-app, jsx plans) in `docs/architecture.md`, `docs/manual-test-checklist.md`, `docs/tasks.md`, `dev-docs/README.md`, `dev-docs/verification/*.md` (incl. `verification-red-checks.md`), `docs/parity/README.md`. Fix links to deleted dev-docs plans. Delete plans for removed features (feature-46, Android 113/114/116, webdav jsx, benchmarks/feature-139) if nothing live refers to them. Remove dangling plan refs in SchemaV5/V8/V10 and their 2 migration tests (comments only).
2. **"Logs Copied"**: the reset Task isn't cancelled, so a second tap within 2 s resets early. Cancel and restart it.
3. **Account section** shows when signed out because `shpindexSync` is always non-nil. Gate it on signed-in state (or show a "Sign in" row instead of an empty section).
4. **Missing badges** (grid + list) are `accessibilityHidden`. Put "missing file" into the cell's VoiceOver label.
5. **Library sortPicker hit region** (0102 a11y audit): make sure it is ≥44×44 without reaching into Continue Reading. Re-enable `LibraryPopulatedTests.testPopulatedStateAccessibilityAudit`, and fix whatever it still flags.
6. **Test hygiene:** `XCTSkipIf(true…)` → `throw XCTSkip`; remove the unused mock `highlight(...)` in DebugBridgeTests; remove stale observer comments in Feature42ReadiumAcceptanceFeaturesVerificationTests.
7. **Five stale ReaderNavigationTests and two LibraryPopulatedTests failing on main:** fix them, or delete them with a one-line reason each if they test removed behaviour. Check first whether 0109 (flaky tests) already handled them.
8. **project.pbxproj:** regenerate with xcodegen (it was hand-edited in 0102/0104/0106/0107), as the **last commit**, alone. Confirm the build and the Fast plan pass after it.

## Constraints
- No reader rendering, position or sync changes.
- Don't touch `scripts/run-tests.sh` or `ci.yml` (0112 owns them).

## Gates
- Fast plan passes. `--plan ReaderRender` passes.
- The a11y audit test runs and passes.
- Simulator screenshot of the library (grid) with the sort button, light + dark.

## Report
Usual `.task-report.md`, with a per-item done/skipped table.
