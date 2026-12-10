---
id: 0093
title: Dark mode by default on a fresh install
owner: claude-sonnet (vreader-0093 worker)
depends-on: none
branch: task/0093-dark-default
---

# 0093 — Dark mode by default on a fresh install

Requested by Eli (2026-12-09): "default for new install should be dark mode".

## Goal
On a fresh install (no saved preference), the app starts in dark mode: library/chrome and the reader theme both default to their dark variants. Existing installs keep whatever the user picked (do not migrate or overwrite saved values).

## Notes
- Find where the defaults live (e.g. `ReaderTheme`/`ReaderThemeV2`, app appearance / color-scheme setting, any `@AppStorage` defaults, settings view defaults, accent defaults in `AccentColor.swift`) and change only the *default* used when nothing is stored.
- If there is a "follow system" option, dark still wins on a fresh install (Eli's ask); the user can switch to system/light afterwards.
- Check first launch end to end: library, reader (EPUB + PDF), settings show the dark selection.

## Acceptance
- Unit test(s): with an empty defaults store, the resolved app appearance and reader theme are dark; with a stored light value, it stays light.
- Fast test plan passes. Report lists the defaults changed.
