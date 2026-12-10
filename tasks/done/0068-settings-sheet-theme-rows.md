---
id: 0068
title: Settings sheet rows ignore the reader theme (white cards in Dark) + a11y audits
owner: claude (coordinator t1b)
depends-on: —
branch: task/0068-settings-sheet-theme-rows
---

# 0068: settings sheet rows follow the reader theme

Found during 0067: in the Display settings sheet, with the reader in Dark
theme while the system is in light mode, section rows render as white cards
with cream text (`sheetCardSurfaceColor` is not applied as the
`listRowBackground`). Text is barely readable. This is the likely cause of
two UI tests that fail on main with "Potentially inaccessible text":
`testSettingsPanelAccessibilityAudit` and
`testReaderSettingsPanelAccessibilityAudit`.

## Scope
1. Make every settings sheet/panel row, section header and footer use the
   reader theme's surfaces and text colours (Light, Sepia/Paper, Dark, OLED, any
   others), independent of the system appearance. Check all sheets reachable
   from the reader's settings (Display, Typography, Theme, etc.).
2. Make both accessibility audits pass. If a remaining audit issue is not
   about contrast/theming, fix it if small; otherwise document it and narrow
   the audit with a commented, specific exclusion.
3. Add a UI or snapshot-style test that fails if a Dark-theme row background
   is light while the system is light (or equivalent check).

## Done when
- Both a11y audits pass; Fast plan green; settings UI tests green.
- Report includes before/after descriptions per theme × system appearance.
