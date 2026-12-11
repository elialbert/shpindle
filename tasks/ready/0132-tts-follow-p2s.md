---
id: 0132
title: Read-aloud follow-along robustness — CJK quotes, repeated passages, backward fallback
owner:
depends-on:
branch:
---

# 0132 — Read-aloud follow-along P2s deferred from #133 (0126)

Codex round 3 on #133 left three P2s, deferred under the review-round cap. See logs/vreader-pr133-review3.md on the coordinator.

1. **CJK quotes:** follow-along quotes snap backward to whitespace, so in text without spaces they start at the paragraph's beginning. This is at vreader/Services/TTS/TTSStartOffset.swift:~157. Snap at a character or grapheme boundary when there's no whitespace nearby. Add a CJK regression test.
2. **Repeated passages:** the quote has no occurrence or context, and Readium's matcher ignores progression. A repro resolved spoken offset 1095 to 87, which defeats the forward-only floor. This is at vreader/Views/Reader/ReadiumEPUBHost+TTSFollow.swift:~125. Add surrounding context (text before and after) to the locator, or reject any match whose resulting progression falls below the floor.
3. **Quote-navigation failure fallback:** it falls back to a progression based on text-length fraction, which can land on an earlier page in image-heavy layouts. This is at vreader/Views/Reader/ReadiumReaderCoordinator+ReadAloud.swift:~75. Guard the destination so follow-along never moves backward.

## Tests
One failing-first test per item, with fixtures: CJK, a repeated passage, and an image-heavy chapter.

## Phone check
- Read aloud from a mid-paragraph selection in a CJK book: it starts at the selection.
- In a book with repeated passages or image-heavy pages, follow-along never jumps backward.
