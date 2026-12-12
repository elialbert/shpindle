---
id: 0126
title: Read aloud starts from page 1 instead of the current page or selection, and leaves no way back
owner: claude-opus (worker vreader-0126)
depends-on:
branch: task/0126-tts-start-position
---

# 0126 — Read aloud starts at the wrong place

Eli, on the phone at 2a559dfa (2026-12-10): "it started reading aloud but it sent me to page 1 with no back button either. it should start from the current page or from the current selected text".

The TTS path changed recently:
- #120 (0115): voices.
- #127 (0116): `TTSChunker` chunks of about 3000 UTF-16 units, `TTSService.startSpeaking`, background audio, `TTSRemoteController`.
- #130 (0124): nonisolated now-playing closures.

The likely suspect is the start offset getting lost in chunking. For example, the chunk index or offset may be computed relative to the chapter or book start, or the reader's "follow the spoken position" jumps to offset 0. Find the real root cause and confirm it with a test. Don't guess.

## Required behaviour
1. **Text selected:** read aloud starts at the start of the selection.
2. **No selection:** it starts at the first visible text on the current page. EPUB is required; do PDF too if read aloud supports PDF.
3. **No jump:** starting read aloud must not move the reader away from the current page. As it speaks, the page follows the spoken text forward only.
4. **Back:** if any jump happens through read aloud, the existing Back affordance (link-jump Back from #126/0114) should offer a way back. If that doesn't fit, report how a user returns to where they were, and propose the smallest fix.
5. Check that the follow-along highlight and the lock-screen chapter title match the real position.

## Tests
- Unit test: chunk start offsets for a start in the middle of a chapter, and for a start inside a selection that spans a chunk boundary.
- A UI or reader-render test: open a book at a later page, start read aloud, and assert the location doesn't jump back to the start.

## Gates
- Fast plan green.
- ReaderRender suite green.
- Every xcodebuild via `guirun buildq`.
- No synthetic CPU load on the shared mini.

## Phone check (for Eli)
1. Open a book in the middle and tap Read aloud: it starts on the current page and stays there.
2. Select a sentence and choose Read aloud (or Speak from here): it starts at that sentence.
