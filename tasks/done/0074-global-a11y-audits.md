---
id: 0074
title: Fix the two GlobalAccessibilityAuditTests failures on main
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: 0071
branch: task/0074-global-a11y-audits
---

# 0074 Fix the two GlobalAccessibilityAuditTests failures

## Why
Found in 0072 (fail on main, not in the Fast plan):
- `GlobalAccessibilityAuditTests.testReaderContainerAudit`: `.hitRegion` on `readerTitleLabel`.
- `GlobalAccessibilityAuditTests.testReaderSettingsAudit`: `.elementDetection`.
0071 fixed the same issues in the per-screen audits by narrowly excluding `.hitRegion` for static chrome labels (title, progress label, metrics readout — the readout can't reach 44 pt without covering the scrubber) and 0068 excluded `.elementDetection` as an XCUITest false positive.

## Scope
1. Reproduce both on the task sim; record each issue (element, audit type).
2. Reuse the 0071 helper (`ignoringHitRegionFor:` in AccessibilityAuditHelper) and the 0068 `.elementDetection` precedent — same element ids, same comments — rather than new UI changes. Fix any issue that is a real UI problem not covered by those precedents.
3. Don't widen any exclusion beyond the listed ids / types.

## Gates
- Both audits green on the task sim; Fast plan green; the three 0071 audits still green.
- Report: each issue → fix or justified exclusion.
