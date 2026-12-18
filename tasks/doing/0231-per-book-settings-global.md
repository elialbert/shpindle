---
id: 0231
title: Per-book reader settings stop leaking into the global defaults
owner: claude-opus (coordinator t1b)
depends-on: []
branch: task/0231-per-book-settings-global
---

# 0231 Per-book reader settings stop leaking into the global defaults

## Why (Eli, 2026-12-18: "do a long pass over the shpindle ios app codebase. there are some bugs hiding, find and fix them")
Coordinator audit 2026-12-18 (logs/audit-1218), finding D1, traced by reading.

## Bug
Open book A, turn on "Custom settings for this book", change font size or theme.
ReaderSettingsPanel binds `$store.typography.*` / `store.theme` directly
(ReaderSettingsPanel.swift ~174-178, 406, 631, 666, 693), and
ReaderSettingsStore's `didSet` (ReaderSettingsStore.swift ~46, 93) persists them
to the global UserDefaults; `suppressPersistence` is set only in
`applyResolvedSettings`/`reconcileFromDefaults`. Book B then opens with A's
settings; turning per-book off (`deletePerBookOverride` → `reconcileFromDefaults`)
cannot bring back the old globals. The app colour scheme (`persistedReaderTheme`
in ShpindleApp) and the Shpindex prefs sync also pick up A's theme.
See also ReaderContainerView.swift ~423-432, 462.

## Fix
While a per-book override is active, panel edits update the live store and the
per-book snapshot only, never global defaults or the prefs sync. Turning the
override off restores the untouched globals. Check every setting the panel
exposes (typography, theme, layout, margins, line spacing, etc.).

## Done when
- Test: per-book on in A, change size + theme → global defaults unchanged;
  open B → B has the globals; A reopens with its override; per-book off in A →
  A shows the globals.
- Test: with per-book off, panel edits still persist globally (no regression).
- Fast plan green; ReaderIntegration plan green (touches reader open).
