---
id: 0086
title: Body text shows through the bottom reader bar
owner: codex (vreader-0086 worker)
depends-on: none
branch: task/0086-bottom-bar-backdrop
---

# 0086 Bug: text shows through the bottom chrome

0036 sim screenshot: with chrome shown, body text shows through the translucent bottom
reader bar (scrubber, progress labels, toolbar). This is probably older than 0036.

## Work
- Confirm it on current main with a sim screenshot (for each theme: paper, light, dark).
- Give the bottom chrome an opaque or blurred background that matches the theme, like the
  top bar. Don't change page layout or the reflow when the chrome shows or hides
  (0006b: bars overlay the page).

## Tests
Before and after screenshots for each theme (the coordinator checks them through a subagent).
Keep the chrome/a11y audits green.
