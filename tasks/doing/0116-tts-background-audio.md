---
id: 0116
title: Read aloud — background audio, lock-screen controls, bar not covering text
owner: claude-sonnet (coordinator t1b)
depends-on: 0115
branch: task/0116-tts-background-audio
---

# 0116 — Read aloud: keeps playing when locked

Eli approved background-audio TTS earlier ("background-audio TTS yes", cut-list decisions). Today the app has no `audio` background mode, so speech stops when the phone locks or the app goes to the background.

## Wanted
1. **Background audio.**
   - Add `audio` to `UIBackgroundModes` in `project.yml` (regenerate with xcodegen) and use the `.playback` / `.spokenAudio` audio session.
   - Read aloud keeps going with the screen locked and the app in the background, and continues across chapter boundaries.
2. **Lock-screen / Control Center controls.**
   - `MPNowPlayingInfoCenter` shows book title, chapter and cover.
   - `MPRemoteCommandCenter` handles play/pause and skip forward/back by sentence (or 15 s, whichever is simpler and reliable).
   - Handle interruptions (calls, Siri) and route changes (headphones unplugged → pause).
3. **Position.**
   - Reading position follows speech while backgrounded, so reopening lands on the spoken page.
   - Position sync pushes at the usual cadence and doesn't spam.
4. **Bar overlap** (0042 P3): the TTS control bar covers the bottom lines, sometimes the line being read. Inset the reader content while the bar is up, or keep the spoken line clear of it (the follow-along scroll accounts for the bar's height).
5. **Keep-awake:** don't hold the screen awake while reading aloud backgrounded (KeepAwakeController).

## Gates
- Fast plan passes. `--plan ReaderRender` passes.
- Tests cover:
  - the session category and mode;
  - remote command handlers;
  - the interruption → pause → resume policy;
  - now-playing info updates per chapter;
  - the spoken line stays clear of the bar.
- Phone-check steps for Eli: lock the phone mid-chapter, listen past a chapter break, use lock-screen pause/skip, unplug headphones, then reopen and land on the right page.

## Report
Usual `.task-report.md`.
