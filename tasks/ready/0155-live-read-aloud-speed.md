---
id: 0155
title: Read-aloud speed slider must change the speech while it is playing
owner:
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

This explains speech that keeps its old speed. It does not explain a label or
slider thumb stuck at "2x" (setting 1.0, the old maximum). Eli's wording could mean
either, so check both.

## Scope
1. When the speed changes during read-aloud, restart from the current word at the new
   speed, as `selectVoice` does. Do it once when the drag settles (end of editing or
   a short debounce), not on every slider step. Same session: no
   `readingStartRevision` bump, follow-along and underline carry on.
2. Paused stays paused, and Resume uses the new speed. Idle only saves the value.
   An unchanged value does not restart. VoiceOver adjust and any other non-drag
   change must also apply.
3. Check that the label and thumb follow the slider across 0.5x-3x, including from a
   saved value of exactly 1.0, and that settings sync (`tts.rate`) does not put an
   old value back after a local change. If either is broken, fix it here; if not,
   say in the report how you checked.
4. Check in the simulator or by test that the rates sent to the synthesizer differ
   across 1.25x, 2x and 3x. Don't change the 0151 mapping without saying so.

## Gates
- A test that fails on main first: change the speed while speaking, and the
  synthesizer gets a new utterance at the new rate from the current word.
- Tests for paused, idle, unchanged value, and several quick changes = one restart.
- Fast plan green via guirun buildq.
