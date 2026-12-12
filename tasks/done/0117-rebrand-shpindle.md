---
id: 0117
title: Rebrand — remove "vreader" from the iOS app; Shpindle everywhere
owner: claude-opus-5-5 (worker vreader-0117)
depends-on:
branch: task/0117-rebrand-shpindle
---

# 0117 — Rebrand: vreader → Shpindle

Eli (2026-12-10): "go through the ios app and remove all references to vreader, replace with our branding." The bundle id (`com.elialbert.shpindle`), display name (Shpindle) and log subsystem are already done. About 7,300 "vreader" hits remain in roughly 1,100 files: the `vreader/`, `vreaderTests/` and `vreaderUITests/` folders and targets, `vreader.xcodeproj`, the scheme, Swift type names (`VReaderApp`, …), the `vreader-debug://` URL scheme, scripts, test plans, `contracts/`, `docs/` and ~550 `dev-docs/` files.

## Wanted
1. **User-visible strings first.** No "vreader"/"VReader" anywhere a user can see it: UI text, alerts, the share sheet, exported file names, the About screen, accessibility labels, the Info.plist usage descriptions, log text that Copy Logs exports. Include a grep listing in the report showing none remain.
2. **Code and project.**
   - Rename the targets, folders, scheme and xcodeproj to `Shpindle` / `ShpindleTests` / `ShpindleUITests` in `project.yml`, then regenerate with xcodegen.
   - Rename the Swift identifiers containing VReader/vreader (e.g. `VReaderApp` → `ShpindleApp`).
   - Rename the debug URL scheme to `shpindle-debug://` (update the scripts and `grant-debug-scheme-approval.sh`).
   - Update `scripts/`, `TestPlans/`, `.github/workflows/ci.yml` and `AGENTS.md`, plus the factory-facing paths they name (e.g. DerivedData/scheme names that `run-tests.sh` and `deploy-phone.sh` expect). List every changed name that scripts outside the repo depend on, so the coordinator can update `factory.sh` and `deploy-phone.sh`.
3. **Persisted identifiers keep working.**
   - Don't rename anything that would lose data on an existing install unless you migrate it: UserDefaults keys, SwiftData/Core Data store names, Keychain service/account names, file and folder names in the app container, background-task ids.
   - Either leave them as they are (list them in the report as "kept for compatibility") or migrate them once on launch, with a test.
   - Eli's phone must keep its library, positions, highlights and sign-in after the update.
4. **Docs.**
   - Rename in `docs/`, `contracts/`, README and `tasks/` text where the name refers to this app.
   - `dev-docs/` is mostly upstream VReader planning history: delete files about removed features or upstream-only plans, and rename the rest. Don't hand-edit 550 files one by one; use scripted renames and review the diff.
   - Old `tasks/done/` files may keep historic branch and path names.
5. **Attribution stays.** Keep `THIRD_PARTY_NOTICES.md`'s VReader section, the upstream licence text and the copyright lines exactly. "This app is a fork of VReader" is required attribution, not branding.

## Constraints
- **Run at a lull:** start only when no other shpindle task branch is open (it conflicts with everything). The coordinator holds other vreader launches while this is in flight.
- Split into commits by phase (strings, project/targets, identifiers, scripts/CI, docs) so review can follow them.
- No behaviour change apart from names.

## Gates
- Fast plan passes. `--plan ReaderRender` passes. CI is green, including on the renamed scheme.
- `git grep -i vreader` shows only: attribution, `tasks/done/` history, and the persisted identifiers listed as kept. Include the final count and the list in the report.
- A clean install and an **upgrade install over the current main build** both work in the simulator: the library, a highlight and sign-in survive the upgrade. Include screenshots of the library after the upgrade.
- `deploy-phone.sh` still works, or the report gives the exact edits it needs.

## Report
Usual `.task-report.md`, plus:
- the kept-for-compatibility list;
- the names that external scripts depend on;
- the grep counts before and after.
