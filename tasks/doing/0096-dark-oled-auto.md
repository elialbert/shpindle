---
id: 0096
title: One Dark theme that uses true black on OLED phones
owner: claude-sonnet-worker (vreader-0096)
depends-on: none
branch: task/0096-dark-oled-auto
---

# 0096 — One Dark theme, true black on OLED automatically

Eli (2026-12-09): "the app should detect if its an oled phone and just do oled for dark, and otherwise do dark, there shouldnt be dark mode and oled mode".

Today `ReaderThemeV2` has both `.dark` (#1a1815) and `.oled` (#000000) as separate user-pickable themes. 0093 (#100) just made `.dark` the default theme.

## Scope
1. **One Dark choice:** remove OLED from every theme picker in the reader settings, app settings and any other place it appears. Users see Paper / Sepia / Dark / Photo, whatever the current non-OLED set is.
2. **Detection:** Dark renders with the OLED palette (true black background and its tuned text colour) on devices with OLED displays, and with the current Dark palette otherwise.
   - Detect via the hardware model identifier (`utsname.machine`), with a table of OLED iPhone/iPad models: iPhone X and later except XR, 11, SE 2/3; recent iPhones such as 16e/17 are OLED; iPad Pro M4 and later.
   - Unknown future identifiers default to OLED on iPhone and to LCD on iPad.
   - The simulator uses `SIMULATOR_MODEL_IDENTIFIER`.
   - Keep the table in one small, unit-tested file.
3. **Migration:** a stored `"oled"` value maps to Dark. The palette still resolves by device, so an OLED user who picked OLED keeps true black. Don't rewrite other stored values.
4. **Everywhere colours resolve:** apply the same rule where the theme reaches EPUB CSS, PDF, chrome, color scheme and the DebugBridge snapshot. Keep a DebugBridge/test override to force either palette.
5. **Tests first:** the model-table lookup; Dark resolves to the OLED palette when the override says OLED and to the LCD palette otherwise; `"oled"` migration; pickers no longer list OLED.

## Gates
- The Fast test plan passes.
- On the sim, Dark shows true black on an OLED-model sim (e.g. iPhone 16) and the LCD Dark palette on an SE-model sim, if available. Screenshots go to the report path only; the coordinator delegates image checks.

## Report
Changes, gates, tests, risks (the model table going stale), and a phone check: Eli's iPhone is OLED, so Dark should be true black, and the theme list should have no OLED entry.
