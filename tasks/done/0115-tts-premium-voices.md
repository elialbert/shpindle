---
id: 0115
title: Read aloud — choose Apple premium/enhanced voices
owner: claude-sonnet (worker vreader-0115)
depends-on:
branch: task/0115-tts-premium-voices
---

# 0115 — Read aloud: premium voices

Read aloud already works: More menu → Read aloud → `TTSControlBar` (play/pause, speed), driven by `vreader/Services/TTS/TTSService.swift` through on-device `AVSpeechSynthesizer`. But `TTSService.startSpeaking` never sets `utterance.voice`, so it always speaks in the default voice, never the Premium/Enhanced voices Eli has downloaded (Settings → Accessibility → Spoken Content → Voices). Eli: "we just need a way to use the apple premium voices."

## Wanted
1. **Voice picker.** Add a voice choice in the Read aloud bar (a compact menu or sheet) and the same choice in app Settings (Reading or Appearance → Read aloud).
   - List `AVSpeechSynthesisVoice.speechVoices()` for the book's language, then other languages under a disclosure.
   - Group them by quality: Premium → Enhanced → Default.
   - Show name, quality and region.
   - Leave out novelty/Eloquence voices by default. Show Personal Voice only if authorised (`requestPersonalVoiceAuthorization`); otherwise leave it out, and don't prompt.
2. **Default voice.** When the user hasn't chosen one, use the best installed voice for the book's language (Premium > Enhanced > Default), not the system default.
3. **Persist** the chosen voice identifier per language and set `utterance.voice` on every utterance. If a saved voice is no longer installed, fall back to rule 2 silently and log it.
4. **Hint.** If no Premium/Enhanced voice is installed for the language, show a one-line hint under the picker: "Download higher-quality voices in Settings → Accessibility → Spoken Content → Voices". Text only: the system Settings page can't be deep-linked.
5. **Preview.** Each row has a play button that speaks one short sample sentence. It stops any current read-aloud first and doesn't move the reading position.
6. **Keep working:**
   - the word highlight and the follow-along from `willSpeakRange`, with premium voices too (they report ranges differently; check the offset maths);
   - the speed slider;
   - switching voice mid-read restarts from the current word.
7. **Prefs sync:**
   - if 0111 (prefs sync, spec §23) has merged when you start, register the voice choice as a **device-scoped** pref, because installed voices differ per device;
   - if it hasn't merged, keep the choice local and note that in the report.

## Constraints
- Stay inside `Services/TTS`, `TTSControlBar` and the Settings Read aloud row.
- Don't touch background audio or the bar's position (task 0116).
- Keep the `SpeechSynthesizing` protocol mockable: add a voice field to `SpeechUtteranceProtocol` and the mock.

## Gates
- Fast plan passes.
- Unit tests cover:
  - voice ranking (Premium > Enhanced > Default; the book's language first);
  - fallback when the saved voice is missing;
  - the voice is set on the utterance;
  - a mid-read voice switch restarts at the current offset;
  - the hint shows only when nothing better than Default is installed.
- The simulator usually has only compact voices. Test against a mocked voice list, and take simulator screenshots of the picker (light + dark).
- Report has phone-check steps for Eli: pick a Premium voice, read aloud, confirm the highlight tracks the words.

## Report
Usual `.task-report.md`.
