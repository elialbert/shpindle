---
id: 0041
title: Small feature cuts and Settings restructure
owner: codex (coordinator t1b)
depends-on: 0040
branch: task/0041-small-cuts-settings
---

# 0041 — Small feature cuts and Settings restructure

Audit 2026-12-06 move 7b (Eli approved all cuts). 0040 removed web-novel
sources and WebDAV backup; this removes the remaining small features and
reshapes Settings into Account, Reading and About.

## Scope
1. Delete, with their views, services, DebugBridge commands, tests and
   fixtures: OPDS catalog (library nav button), reading stats and sessions
   (dashboard + Settings profile card; drops the flaky
   ReadingDashboardViewModelTests), replacement rules, HTTP cloud TTS
   (HTTPSpeechSynthesizer, HTTPTTSChunkPlayer, HTTPTTSConfigStore,
   HTTPTTSSettingsView — KEEP on-device AVSpeechSynthesizer TTS), collections,
   AutoPageTurner, the no-op "Help & Feedback" row, ScreenSpaceDemo.swift.
2. Move XCUITestMockSpeechSynthesizer out of release code (behind
   `#if DEBUG` or into test support).
3. Slim Diagnostics to a "copy logs" action; keep the os_log plumbing.
4. Restructure Settings into three sections: **Account** (Shpindex sign-in,
   sync), **Reading** (what's left of reading/TTS prefs), **About** (version,
   licences/acknowledgements from 0037, copy logs).
5. Cheap 0040 leftovers: unreachable Kindle `.restore` path and
   KindleMetadataExtractor use in BookImporter if unused; unused ZIP
   extraction helpers in vreaderTests/Helpers/ZIPWriter.swift; orphaned backup
   fixture; one-time cleanup of old WebDAV Keychain/UserDefaults entries.
6. Do NOT remove SwiftData entities or persisted properties (ReadingSession,
   ReadingStats, ContentReplacementRule, Collection fields…); leave them
   unused for task 0034. Existing stores must still open.
7. Do not touch the reader chrome/layout (0006/0006b) or search.

## Acceptance
- Build succeeds; Fast test plan green (list any failure that also fails on
  unmodified origin/main).
- grep for OPDS, ReplacementRule (except kept model), HTTPSpeech, AutoPageTurner,
  ScreenSpaceDemo, ReadingDashboard finds nothing outside kept SwiftData models.
- Screenshot of the new Settings root (simulator, no personal data).
- Report: lines removed, files deleted, what was kept and why.
