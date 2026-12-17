---
id: 0228
title: Saving a note sometimes turns the page back one
owner: claude-opus (worker vreader-0228)
depends-on: []
branch: task/0228-note-save-page-back
---

# 0228 Saving a note sometimes turns the page back one

## Why (Eli, 2026-12-16)
"after i add a note and click save it sometimes ends up backwards 1 page …
i couldnt reproduce, happened on first note only just now." Eli's own bug, so
OK despite maintenance mode. Build 2100.

## Telemetry (prod diagnostics, eli, 2026-12-17 UTC; excerpt in
`~/factory/logs/vreader-note-back-page-telemetry.txt` on the desktop)
- 03:18:29.29 progress 0.52551 (resting page).
- 03:18:32.183 position pull; 03:18:32.187 ink push. These sync passes fire
  right after the note sheet's Save (save → push flush).
- 03:18:32.200 `(TimeLeft) turn started/ended turned=true` and perf
  `swipeBackward` (totalMs 166, ends 03:18:32.360): the reader went BACK one
  page with no swipe from Eli at the same moment as the save.
- 03:18:32.246 annotation push: highlights 1 (the note is a highlight with a
  note), applied 1.
- 03:18:32.510 progress 0.52503 (one page back). Eli then turned forward twice
  (32.865 → 0.52551, 33.278 → 0.52600).
- Only the first note of the session did it; later highlights/deletes at
  03:19–03:20 didn't.

## Leads (unconfirmed)
1. The Save tap (or the sheet dismissal) reaching the reader's backward
   tap/edge zone or swipe recognizer as the sheet goes away (touch-through,
   or a pan recognizer that saw a touch begin under the sheet).
2. Something on save (annotation apply/decoration refresh, first-note-of-
   session path, selection clear) re-navigating to a stale/selection locator
   that resolves to the previous page, logged as `swipeBackward`. Find what
   sources a `swipeBackward` perf op besides a real gesture.
Root-cause it in code first (Opus, hard: gesture/position race). Don't fix by
guess.

## Done when
- Root cause named in the report with the code path.
- Fix keeps the page after saving a note (and a highlight/reply) — first note
  of a session included — and a test covers the path that misfired.
- If a cause can't be confirmed, add a log line that distinguishes the leads
  (e.g. who requested the backward turn) and say so.
