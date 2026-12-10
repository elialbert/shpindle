---
id: 0104
title: Cleanup epic 3 — sort overlay tap overlap, dangling doc refs
owner: claude-sonnet (coordinator t1b)
depends-on: 0103
branch: task/0104-cleanup-overlay-refs
---

# 0104 — Cleanup epic 3: sort-menu overlay overlap, dangling doc references

These are follow-ups from the #112 review (`logs/` is not in the repo, so the items are listed here). Verify each item on current main first.

## Wanted
1. **Sort-menu hit area (bug).** #112 gave the library sort menu a 44x44 pt hit area through an overlay on the header. That area now reaches about 10–14 pt into the Continue Reading rail in grid mode, so a tap on the top of the rail opens the sort menu. In list mode the header is a `List` row, which may clip the hit area to under 44 pt.
   - Keep 44x44 pt, but take the extra height from the header itself (for example by making the header row tall enough), not by overlapping the rail.
   - Check both grid and list modes.
   - The a11y audit `LibraryPopulatedTests.testPopulatedStateAccessibilityAudit` must still pass.
   - Add a UI test, or a geometry assertion, that the sort control's frame does not intersect the Continue Reading rail.
2. **Dangling references to deleted plans** in comments: `vreader/Models/Migration/SchemaV5.swift`, `SchemaV8.swift`, `SchemaV10.swift`, `vreaderTests/Models/Migration/SchemaV8MigrationTests.swift` and `SchemaV10SourceKeyMigrationTests.swift`. Replace each with a one-line summary of the point plus "(plan removed in #112; see git history)".
3. **Stale doc links and mentions:**
   - In `dev-docs/verification/*.md`, fix or remove links to deleted plans and to `docs/parity/README.md`.
   - Remove WebDAV/TXT mentions in `dev-docs/README.md` and `dev-docs/verification-red-checks.md`.
   - Remove jsx comments naming deleted Android jsx files.
   - Even out the comment wrapping in `vreaderUITests/Verification/Feature42ReadiumAcceptanceFeaturesVerificationTests.swift` (around lines 17 and 182).

## Constraints
- The only behaviour change is item 1. Do not touch the Shpindex sync code.

## Gates
- The Fast test plan passes (re-run after any rebase).
- `--plan ReaderRender` passes.
- `LibraryPopulatedTests` passes.
- Simulator check of the library header in grid and list mode, in a **true light** theme and in dark: check the theme setting in the app, not just the simulator appearance. Put the screenshot paths in the report and say how light theme was set.

## Report
Cover:
- the overlay fix, with before and after geometry;
- the references fixed;
- skipped items;
- screenshots.
