---
id: 0158
title: UI smoke test that drives read-aloud end to end (play, speed change, Now Playing)
owner: claude-sonnet (coordinator t1b)
depends-on: none
branch: task/0158-read-aloud-ui-smoke
---

## Goal
Three read-aloud regressions reached the phone in two days while passing review and
unit tests (retro 2026-12-11):
- #133: speech crashed out of memory on a huge text chunk.
- #130: a main-actor-isolated MediaPlayer cover-art closure crashed when called off the main thread.
- #155: the speed stuck at 2x.

Add a UI test (ReaderRender/UI-test target, runs in the Fast or Render plan, whichever
CI and `render-then-deploy.sh` already gate on) that:
1. Opens a fixture book with a long chapter (at least one chunk larger than the old
   crash threshold).
2. Starts read aloud and waits until follow-along advances (spoken range moves).
3. Changes the speed via the real control (e.g. 1x → 1.5x → 1x) and asserts the
   engine rate follows (via an accessibility value or debug hook, not timing).
4. Triggers the Now Playing / remote-command update path (cover art included) and
   pauses/resumes.
5. Asserts the app is still running at the end (no crash), then stops.

Keep it under ~60 s and deterministic. No timing-based assertions on speech duration.

## Acceptance
- [ ] Test fails on a build with #130's crash reverted (sanity-check once locally, note in report).
- [ ] Passes 3/3 sequential runs on the mini (no stress loops).
- [ ] CI green; runtime noted in the report.
