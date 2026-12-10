---
id: 0097
title: Polish follow-ups from #100, #102 and #103 (theme defaults, keep-awake, OLED)
owner: claude-sonnet (worker vreader-0097)
depends-on: none
branch: task/0097-polish-followups
---

# 0097 — Review follow-ups for dark default, keep-awake and auto-OLED

These are the small P2/P3 items from the reviews of PRs #100, #102 and #103 (logs/vreader-pr100-review.md, logs/vreader-pr102-review.md, logs/vreader-pr103-review.md; the coordinator includes the relevant excerpts in the brief). Make no behaviour change beyond what is listed.

## Scope
1. **Keep-awake robustness (#102 P2-1, P2-4):** the controller resets the idle timer on deinit. Replace the app-wide "I disabled it" flag with ownership that is safe under two overlapping readers or a double onAppear: for example, a reference count or a per-owner token, where only the last owner releasing it re-enables auto-lock. Remove or fix the dead `onChange` on the store setting, so that changing the setting while in the reader takes effect immediately.
2. **Keep-awake activity (#102 P2-2):** EPUB chrome taps, text selection and presenting sheets (highlight menu, settings) count as activity and restart the window.
3. **Keep-awake tests (#102 P2-3):** cover the expiry timer actually firing (inject a clock or scheduler) and the overlap and ownership behaviour.
4. **Theme leftovers (#100 P3, #103 P2-3):** rename `defaultTheme_isPaper`; fix the stale "paper default", "OLED" and "5 themes" comments; make the PDFReaderContainerView (3 sites) and SearchView/SearchResultRow fallbacks use `?? .default` / `ReaderThemeV2.default` instead of `.paper`.
5. **OLED test isolation (#103 P2-1):** mark DisplayTechnologyTests (or the override test) `.serialized`, or otherwise stop the global override racing parallel suites.
6. **OLED iPads (#103 P2-4):** add any currently shipping OLED iPad Air or iPad mini identifiers to the table, if any exist. If none do, add a comment saying where to add them.

## Gates
- The Fast test plan passes, apart from the two ReadiumEPUBReopenPageTests stale line-fit failures that are known on main.
- New tests for items 1–3.

## Report
Changes per item, gates, tests, risks, and a phone check for Eli.
