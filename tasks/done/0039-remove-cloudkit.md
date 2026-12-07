---
id: 0039
title: Remove CloudKit sync
owner: claude
depends-on: 0028
branch: task/0039-remove-cloudkit
---

# 0039 — Remove CloudKit sync

Audit 2026-12-06 move 6 (Eli approved all cuts). `FeatureFlags.sync` defaults
to false and nothing turns it on, so the CloudKit sync code is dead. Shpindex
is the app's only sync now (ShpindexSyncCoordinator, ink sync, uploads): keep it.

## Scope
1. Delete `vreader/Services/Sync`, `vreader/Views/Sync`, `FeatureFlags.sync`,
   the CloudKit import, and their tests and fixtures.
2. Remove the iCloud/CloudKit entitlement and capability from project.yml and
   the entitlements files, if nothing else needs it.
3. Remove sync-only settings rows, DebugBridge commands and launch-time setup.
4. Do NOT remove SwiftData entities or persisted properties (sync metadata);
   leave them unused. Schema changes are task 0034's job.
5. Do not touch Shpindex sync, ink sync, uploads, or the WebDAV backup
   (another task is removing that).

## Acceptance
- Build succeeds; Fast test plan green (except failures that also fail on
  unmodified origin/main — list them).
- `grep -ri cloudkit` finds nothing in app or test code (except kept SwiftData
  fields, listed in the report).
- Report: lines removed, files deleted, what was kept and why.
