---
id: 0033
title: Drop libmobi and the native Foliate Kindle reader (conversion moves to Shpindex)
owner: claude
depends-on: 0029, 0012
branch: task/0033-drop-kindle-native
---

# 0033 — Drop libmobi and the native Foliate Kindle reader

Owner decision 2026-12-06 (audit move 7): Kindle conversion moves to Shpindex.
The app drops libmobi (vendored C, LGPL static link) and the native Foliate
AZW3/MOBI reader (FoliateSpikeView etc.). Shpindex already sniffs BOOKMOBI
(.mobi/.azw/.azw3) and converts to EPUB server-side; task 0029 made the app
upload phone-imported books to Shpindex.

## Scope
1. Delete libmobi (sources, module map, build settings, bridging), the
   convert-on-import path (`kindleConvertOnImport` flag and converter glue),
   the native Foliate reader (FoliateSpikeView*, Foliate host/bridge/JS
   that only it uses), their tests, fixtures and DebugBridge/UI-test hooks
   (e.g. `config.disableKindleConvert`, `test_seed_miniAzw3`).
2. Import of .mobi/.azw/.azw3 on the phone: no longer converted locally.
   Behaviour: if signed in to Shpindex, upload it via the existing 0029
   upload path and tell the user it will appear as an EPUB once the server
   converts it (the Shpindex library / download flow); if not signed in,
   refuse cleanly with a message saying Kindle files need Shpindex. Never
   crash. Do not add new network code beyond calling the existing upload.
3. Existing library entries in a Kindle format (raw AZW3/MOBI imported
   earlier): show as unsupported with the same message; the user can delete.
   Keep persisted/synced enum raw values decodable (schema changes are 0034).
4. Keep anything shared with EPUB (Readium) or PDF. Shared Foliate JS that
   anything else still uses stays; list it.
5. Update licence notices/README mentions of libmobi if present (full
   licence pass is 0037).

## Acceptance
- Build succeeds; Fast test plan green (list failures that also fail on origin/main).
- No references to libmobi or the deleted Foliate types remain (grep).
- Report: lines removed, files deleted, import behaviour, what was kept and why.
