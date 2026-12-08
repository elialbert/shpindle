---
id: 0049
title: HUD stops opening after paging onto a highlighted page (regression)
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0049-hud-dead-after-highlight-page
---

# 0049 — HUD dead after paging onto a highlight (Eli 2026-12-07, phone, build f7b563e5)

**Urgent regression** on main f7b563e5 (#51 image viewer + #52 reopen restore, on top of c4ed0df7).

Eli: "on my test book when i page to a page with a highlight (regular kind) i can no longer open the hud on any page until i hard restart the app". Images work fine.

Wanted:
1. Find which change caused it (likely #51's reader tap routing / tap observer / margin strip overlays, or #52's restore/held locations; check by testing on c4ed0df7 vs the #52 merge vs main). Name the root cause.
2. A failing test first: UI test with a fixture book that has a regular highlight: open, page onto the highlighted page, tap the centre → HUD shows; page on and tap again → HUD shows. Plus a unit test at the tap-routing level if that is where it breaks.
3. Fix it without regressing #51 (image viewer, side-third page turns, margin taps dismiss HUD) or #52 (reopen lands on the saved page).

Done when: the new tests fail before and pass after; build + Fast green; EPUBImageViewerTests, Task0022OverlayDismissTests, Task0047ReopenPageTests green; report names the culprit commit and root cause.
