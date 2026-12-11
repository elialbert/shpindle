---
id: 0141
title: UI-test audit tightening + small leftovers
owner: claude-sonnet (worker vreader-0141)
depends-on:
branch: task/0141-uitest-audit-tightening
---

# 0141 — Tighten the UI-test audits and clear small leftovers

Small, test-focused tasks (Sonnet).

1. **#129 follow-up:** `testReaderChromeAudit` (task 0071) still exempts `readerProgressLabel` and `readerMetricsReadout` from the hitRegion check. Narrow the exemption to `readerTitleLabel`, as #129 did for the AX5 and dark audits. If the progress label (the Go-to-page button once a page map exists) fails, fix its hit region rather than re-exempting it.
2. **#73 follow-ups:**
   - The vertical `SettingsSliderRow` variant is missing `fixedSize` on its value text.
   - Audit the remaining Display labels for clipping.
   - The test should assert the value text.
   - Replace the bare `title.exists` with a wait.
3. **#140 leftover:** `tasks/done/0129-flaky-reopen-tests.md` has its "Outcome / scope note" section duplicated (~lines 22–25). Remove the second copy.

## Acceptance
- The audits pass with the narrower exemptions, and the full UI suite is green via `guirun buildq`.
- No busy loops, stress tools or synthetic CPU load.
