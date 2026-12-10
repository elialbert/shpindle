---
id: 0119
title: Sync read-aloud voice + rate prefs (register in ShpindexPrefCatalog)
owner: claude-sonnet (worker vreader-0119)
depends-on: 0111 (#119), 0115 (#120)
branch: task/0119-tts-prefs-sync
---

# 0119 — Sync the read-aloud voice and rate across devices

0115 (#120) persists the TTS voice (per language) and speech rate locally in UserDefaults (`TTSPreferences`). 0111 (#119) added prefs sync (`ShpindexPrefCatalog`, §23 keys). These were built in parallel, so the TTS prefs aren't synced.

## Wanted
1. Register the speech rate as a **global** synced pref.
2. Register the voice choice with **device_type** scope, because installed voices differ per device. Use one key per language, or a map value — follow what the §23 catalog supports; check `docs/specs` on shpindex if a new key is needed.
3. A synced voice id that isn't installed on this device falls back silently to the best installed voice (the 0115 behaviour). Never show an error.
4. Tests: catalog round-trip for both keys, and fallback when the voice is missing.
