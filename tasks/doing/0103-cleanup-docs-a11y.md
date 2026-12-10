---
id: 0103
title: Cleanup epic 2 — stale docs, #111 P3s, library sort-button hit region
owner: claude-sonnet (coordinator t1b)
depends-on: 0102
branch: task/0103-cleanup-docs-a11y
---

# 0103 — Cleanup epic 2: stale docs, #111 leftovers, sort-button hit region

Second task of the "cleanup the code" epic Eli approved on 2026-12-06. Verify each item still applies on current main first; skip and report any that are already fixed.

## Wanted
1. **Stale docs.** Remove or trim mentions of features that were cut: WebDAV, CloudKit/iCloud backup, TXT/Markdown, web novels, in-app Kindle conversion, the legacy EPUB engine, and the Android port. These are in `docs/architecture.md` (~99 lines), `docs/manual-test-checklist.md`, `docs/tasks.md`, `dev-docs/plans/20260503-feature-46-materializing-restore.md`, the Android-port plans (113/114/116 and similar), the webdav design jsx, and `benchmarks/feature-139`.
   - Delete historical plans for cut features outright.
   - In living docs (architecture, manual test checklist), trim the text so it describes what exists now.
2. **#111 review P3s:**
   - Delete the unused mock `highlight(startUTF16:endUTF16:color:)` in `vreaderTests/Services/DebugBridge/DebugBridgeTests.swift`.
   - Fix the stale comments about the removed highlight observer in `vreaderUITests/Verification/Feature42ReadiumAcceptanceFeaturesVerificationTests.swift`.
3. **Bug fix (the one allowed behaviour change):** the library `sortPicker` hit region is 44x16 pt, which fails the accessibility audit `[hitRegion]` check.
   - Make its tappable area at least 44x44 pt without visibly changing the layout, for example with a content shape or a frame on the label.
   - Un-skip `LibraryPopulatedTests.testPopulatedStateAccessibilityAudit` and make it pass.
   - If the audit then finds other issues, fix the cheap ones and list the rest in the report.

## Constraints
- Apart from item 3, there are no behaviour, UI or schema changes.
- Do not touch the Shpindex sync code.

## Gates
- The Fast test plan passes (re-run after any rebase).
- `--plan ReaderRender` passes.
- The `LibraryPopulatedTests` UI tests pass.
- Simulator check of the library toolbar in light and dark, before and after, with screenshot paths in the report.

## Report
Sections:
- docs removed or trimmed;
- P3s fixed;
- the hit-region fix and audit result;
- skipped items;
- screenshots.
