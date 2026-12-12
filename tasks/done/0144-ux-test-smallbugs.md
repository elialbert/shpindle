---
id: 0144
title: Small UX/test bugs from 0108/0110 follow-ups
owner: claude-sonnet (worker vreader-0144)
depends-on:
branch: task/0144-ux-test-smallbugs
---

# 0144 — Small UX and test bugs (0108/0110 follow-ups)

Sonnet task. **First, verify that each item still reproduces on origin/main.** Skip any that are already fixed and say so in the report.

1. **Settings sheet chrome lags a theme change (0110):** after you change the theme on Settings › Appearance › Display, the Display page updates live, but the Settings sheet's own chrome (navigation bar, background, list rows) keeps the old colours until the sheet is reopened. Make the whole sheet follow the theme live. Add a UI or unit test that asserts the chrome colour after a theme change, if that is feasible.
2. **The copy-logs UI test in SettingsRootTests fails on main (0110 worker report):** verify this, find out why CI doesn't catch it (is the test excluded from the plan?), then fix the test or the product.
3. **Reading speed re-blended on every counted turn (0108):** the global reading speed is re-blended on every counted page turn instead of once per book or session, so a single book skews it. Blend once per book, at close or at a checkpoint, and add a unit test.

## Acceptance
- Each item is fixed, or reported as already fixed.
- The Fast plan is green via `guirun buildq`.
- No busy loops, stress tools or synthetic CPU load on the shared mini.
