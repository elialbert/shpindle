---
id: 0004
title: Kindle-like reading typography with Literata
owner: agy (coordinator t1b)
depends-on: PR #2 (fork setup)
branch: task/0004-literata-typography
---

# 0004 — Kindle-like reading typography with Literata

The owner wants text that reads like Kindle. Kindle's font (Bookerly) is
proprietary and can't be bundled.

## Wanted

1. Bundle **Literata** (SIL Open Font License, the font Google made for
   Play Books) in its regular, italic, bold and bold-italic weights, with its
   license file. Make it the default EPUB reading font, applied through
   Readium's font-family preference, and keep the existing font choices.
2. Kindle-like defaults: justified text with hyphenation, line height about
   1.4–1.5, and moderate margins. Defaults only: existing user settings win.
3. Add the font to the app's third-party notices.

## Done when

The default book renders in Literata with the new defaults, and the
settings still change them. A screenshot of a page is in the report, and the
license file is bundled.
