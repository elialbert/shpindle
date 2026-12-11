---
id: 0133
title: Read aloud — underline the spoken text, start exactly where I am, Stop stays put (includes 0132)
owner: claude-opus worker (mini vreader-0133)
depends-on:
branch: task/0133-tts-underline-start-stop
---

# 0133 — Read-aloud follow-up on the phone at 414eb799 (#133)

Eli, 2026-12-10: "read aloud is still not quite right. can you underline where it's reading? its not going back to page 1 anymore but its still not quite where i am. and then when i hit stop the page goes back to where i was"

## Required
1. **Underline what's being spoken.** Show the current sentence (or the current word, if word boundaries are reliable) with an underline or soft highlight decoration in the EPUB reader, via Readium decorations. It must not be a stored highlight, and it is removed on Stop. It follows page turns.
2. **Start exactly where I am.** With no selection, start at the first word visible at the top of the current page. With a selection, start at the selection's first word. Find out why #133 still starts "not quite where I am": compare the visible-range start against the computed charOffset/quote on the phone-like fixture. Add a DEBUG log line (category `tts`) that records the visible first words and the start quote, so a phone log can confirm it.
3. **Stop stays where reading reached.** On Stop or end, the reader stays on the page currently being read and does NOT return to where reading began. This reverses the 0126 "Back returns to start" behaviour; Eli's call is to stay put. The existing Back button or history may keep an entry for the starting point, but nothing navigates automatically.
4. **Fold in 0132's three P2s** (CJK whitespace snap, repeated-passage matches with no forward floor, backward fallback in image-heavy layouts). See tasks/ready/0132 and logs/vreader-pr133-review3.md. 0132 will be closed as merged into this task.

## Tests
- Failing-first tests: start offset equals the first visible word (on uneven/RTL fixtures); Stop leaves the reader's location unchanged; the decoration is applied and moves with the utterance, and is cleared on Stop.
- The 0132 fixtures.

## Phone check
In a mid-book page, Read aloud: the underline starts on the first word at the top of the page and follows the speech across a page turn. Stop: the page stays where the reading reached.

## Update — Eli, 2026-12-10, later (this is the main bug)
"i think it actually maybe is starting where its supposed to, for reading, but the page is changing to some other spot, weirdly, and then changing back to where it was when i hit stop. maybe reflowing?"

So the **audio starts correctly**, but **follow-along navigation moves the page to the wrong spot** as soon as reading starts. Stop then returns to the origin (the 0126 Back-to-start behaviour). Item 2 above becomes "verify only"; the primary fix is:
- **Don't navigate while the spoken range is visible.** At start, the page is already correct, so follow-along must not call `go(to:)` at all. Only turn forward when the spoken range moves past the last visible position, and prefer a plain `goForward()` page turn over a quote locator.
- Find the cause of the wrong jump: a quote-locator match landing on another occurrence (see 0132 item 2), a progression fallback, or a reflow or relayout triggered by applying a decoration or by the TTS audio session or the Now Playing UI changing the safe area or viewport. Add a DEBUG `tts` log line for each follow navigation (the reason, the from and to locators).
- A test must fail on the current code: start read aloud on a mid-chapter page, and the reader location is unchanged before the first page-end crossing.
