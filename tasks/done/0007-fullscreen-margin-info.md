---
id: 0007
title: Full-screen margin info: percent read and the time
owner: claude
depends-on: PR #2 (fork setup)
branch: task/0007-fullscreen-margin-info
---

# 0007 — Full-screen margin info: percent read and the time

Owner request. In full-screen reading, small displays in the margins, as on
Kindle.

## Wanted

1. In full screen, show **percent read** and the **current time** in small,
   low-contrast type in the top and/or bottom margins, without overlapping
   the text.
2. On by default, with a reader setting to turn each item on or off.
3. Percent updates on every page turn, and the time once a minute.
4. Follows the reader theme (dark mode: dim text on the dark background).

## Done when

Unit tests cover the preference defaults and the percent formatting.
Simulator screenshots in full screen show both items, in light and dark.
