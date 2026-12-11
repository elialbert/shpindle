---
id: 0155
title: Read-aloud speed slider must change the speech while it is playing
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0155-live-read-aloud-speed
---

## Goal
Eli on build 1.0.0 (2024), 26044ab8, 2026-12-11: "for read aloud - the speed isnt
changing when i move the slider. seems to be stuck at 2x".

## What the code shows (read, not reproduced on a device)
- `TTSService.rate`'s setter only saves the value. `AVSpeechUtterance.rate` is set
  once, in `speakUtterance`, and cannot change for an utterance already speaking.
- Chunks are up to 3000 UTF-16 units (`TTSChunker.maxChunkLength`), so a new speed
  is not heard until the current chunk ends, which can be minutes later.
- `selectVoice` already restarts from the current word; the speed has no equivalent.
  This gap is older than #155.

Eli confirmed (2026-12-11): "the 2x label does change with the slider but the voice
stays the same. and actually doesnt change speed even at next underline section".
The underline moves per sentence and a chunk holds many sentences, so that fits the
cause above. Still confirm that the next chunk does get the new rate.

## Scope
1. When the speed changes during read-aloud, restart from the **next** word at the new
   speed (Eli: "probably should start from the next word, not the current word"), so
   the word being spoken is not repeated. `selectVoice` is the pattern, but it restarts
   at the current word; leave it as is. Handle no next word (end of text: let it
   finish), punctuation, and text without spaces (CJK). Do it once when the drag settles (end of editing or
   a short debounce), not on every slider step. Same session: no
   `readingStartRevision` bump, follow-along and underline carry on.
2. Paused stays paused, and Resume uses the new speed. Idle only saves the value.
   An unchanged value does not restart. VoiceOver adjust and any other non-drag
   change must also apply.
3. The label already follows the slider (Eli). Check that settings sync (`tts.rate`) does not put an
   old value back after a local change. If it does, fix it here; if not, say in the
   report how you checked.
4. Check in the simulator or by test that the rates sent to the synthesizer differ
   across 1.25x, 2x and 3x. Don't change the 0151 mapping without saying so.

## Gates
- A test that fails on main first: change the speed while speaking, and the
  synthesizer gets a new utterance at the new rate from the next word.
- Tests for paused, idle, unchanged value, and several quick changes = one restart.
- Fast plan green via guirun buildq.
