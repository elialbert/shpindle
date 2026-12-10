---
id: 0102
title: Cleanup epic 1 — dead code, stale tests, task-file hygiene (no behaviour change)
owner: claude-sonnet (worker vreader-0102)
depends-on: 0101
branch: task/0102-cleanup-dead-code
---

# 0102 — Cleanup epic 1: dead code, stale tests, task-file hygiene

First task of the "cleanup the code" epic Eli approved on 2026-12-06: per-area cleanup with **no behaviour change**, same review gate. This one covers dead code, broken or stale tests, and task-file bookkeeping. Verify each item still applies on current main before touching it; skip any that is already fixed and say so in the report.

## Wanted
1. **Dead code** (delete it if it has no production callers; confirm with grep and say how in the report):
   - `vreader-debug://highlight` / `.debugBridgeHighlightCommand`, which has no observer.
   - `CalibrationTarget.md` (and its loader) if it has no production callers.
   - `ReaderSearchCoordinator.indexBookContent`.
   - The unreachable Kindle `.restore` path and `KindleMetadataExtractor` use in `BookImporter`.
   - Unused ZIP extraction helpers in `vreaderTests/Helpers/ZIPWriter.swift`, and an orphaned backup fixture that is still bundled.
   - `AppConfiguration.apiBaseURL` if unused.
   - Stale comments: v3 locate-bloom in `DebugSnapshot.swift` and `RealDebugBridgeContext+Snapshot.swift`.
   - dev-docs pages that describe removed features (WebDAV, CloudKit, TXT/MD, web novels, Kindle conversion in-app): delete them or trim them to what exists.
2. **Stale tests:**
   - Five `ReaderNavigationTests` and two `LibraryPopulatedTests` were reported failing on main. Run them. For each one that still fails, either fix the test to match current, intended behaviour, or delete it if it tests something that no longer exists. Give the reason for each in the report. Do not change app behaviour to make a test pass; if a test catches a real bug, leave it, mark it skipped with a reason, and report it.
3. **Task-file hygiene:** `tasks/doing/` on main holds many tasks that have merged. For each file in `tasks/doing/`, check git log or the merged PRs. If it is done, `git mv` it to `tasks/done/`. If you can't tell, leave it and list it in the report.

## Constraints
- No behaviour change, no UI change, no schema change.
- Do not touch the sync code (`Shpindex*`, `PersistenceActor+Shpindex*`); its follow-ups are separate.
- Keep the diff reviewable: if the dead-code part grows past ~1500 deleted lines, stop and report what remains.

## Gates
- The Fast test plan passes (re-run after any rebase).
- `--plan ReaderRender` passes.
- The app builds for the simulator.

## Report
Sections: what was removed (with the grep evidence), tests fixed/deleted/skipped (with reasons), task files moved, items skipped because they were already fixed, and anything that looked like a real bug.
