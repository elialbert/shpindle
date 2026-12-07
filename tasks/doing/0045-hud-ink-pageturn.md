---
id: 0045
title: HUD hidden on open; ink toolbar hides while drawing; faster page turn
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0045-hud-ink-pageturn
---

# 0045 — Reader polish (Eli 2026-12-07)

1. "newly opened books should start without hud displaying, unlike now."
   Opening any book (EPUB and PDF, first open and reopen) starts with the HUD
   hidden; a tap shows it.
2. "instead of a button to move the ink toolbar up, just hide it while user is
   drawing and then show again when finger lets up." Remove the top/bottom
   toggle button from #46 and its `inkDrawToolbarAtTop` preference (clean up
   the stored default). Fade the draw toolbar out when a stroke or erase
   begins, back in on touch end/cancel. No text/ink reflow. Update the #46 UI
   test.
3. "page turn animation should be 15% faster." Cut the page-turn animation
   duration by 15% (EPUB and PDF, tap and swipe turns); interactive swipes
   still track the finger. Report old → new durations.

## Done when
- Build passes and Fast is green; tests for each item; screenshots of a freshly
  opened book (HUD hidden) and of draw mode.
