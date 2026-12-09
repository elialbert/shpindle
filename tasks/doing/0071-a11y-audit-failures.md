---
id: 0071
title: Fix the pre-existing accessibility-audit UI test failures
owner: Claude Sonnet (coordinator t1b)
depends-on: 0065, 0068
branch: task/0071-a11y-audit-failures
---

# 0071 Fix the pre-existing accessibility-audit UI test failures

## Why
Three XCUITest accessibility audits fail on main (not in the Fast plan, so CI never sees them):
- `ReaderSettingsTypographyTests.testSettingsPanelAccessibilityAudit`: "Potentially inaccessible text" (found in 0065).
- `testReaderSettingsPanelAccessibilityAudit` (found in 0067; 0068 fixed the Dark-theme row background, which may have been the cause — re-check).
- `testReaderChromeAccessibilityAudit`: "Hit area too small" (seen in 0068).
Also #73 follow-up: audit the remaining Display labels for clipping at large Dynamic Type (only the slider header was fixed).

## Scope
1. Run each audit on main and record the exact issues (element, audit type).
2. Fix real problems in the UI (hit targets ≥ 44 pt, text contrast/labels, clipping). Exclude an audit type only when the issue is a known XCUITest false positive, with a one-line comment saying why (precedent: 0068 excluded `.elementDetection`).
3. Make all three audits pass, and keep them out of the Fast plan unless they're stable and quick.

## Gates
- All three audits green on the task sim; Fast plan green.
- Report lists each original issue → fix or justified exclusion.
