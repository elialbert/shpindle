---
id: 0247
title: Note links from Updates are a visit - saved place doesn't move; "Back to Updates" returns you
owner: claude worker vreader-0247 (Opus 5.5)
depends-on: []
branch: task/0247-updates-visit-mode
---

# 0247 Updates note links: a visit, not a move

## Why
Eli (2026-12-21) uses Updates for async conversation with Sara: she replies to his notes, he taps through to see them. Since 0245 (#253), tapping a note in Updates opens the book at that note. That probably also moves and syncs his saved reading place to her spot, so his place regresses if the note is behind him. **Verify this first** and say in the report what happened before the fix. He also wants to work through several replies in a row without losing his spot ("a back to notifications button ... which would also have the effect, behind the scenes, of returning me to my actual spot in the book as i leave her spot").

## What
- A book opened from an Updates note link (`TeammateAnnotationLinkOpener` path) starts in **visit mode**:
  - It shows a small "Back to Updates" pill (a top or bottom overlay that doesn't cover the note card or text selection; VoiceOver button).
  - While in visit mode, the saved reading position is not written, synced, or counted as a reading session. That covers local save, shpindex position push, reading-time sessions and PositionTrace turns; tag them `visit` or skip them, whichever is cleaner, and say which.
- **Leaving:**
  - Tapping "Back to Updates" closes the book and reopens the Updates sheet, scrolled to and expanded on the same row if that's cheap.
  - Closing the book normally also ends the visit. The saved place stays what it was before the visit, so the next open lands there.
  - Backgrounding or terminating mid-visit must not save the visited spot either.
- **Becoming real reading:** if the user turns pages away from the note (a few turns, e.g. 3 or more, or leaves the note's chapter), the visit becomes a normal session from that point. The pill goes away, and the position saves as usual. Constant is owner-may-flip.
- Opening the book any other way, including "Open book" in Updates, is unchanged.
- Already-open book case from 0245 (`--update-link-while-open`): same visit rules.
- Telemetry: the `UpdateCenter` deep-link line gains `visit=start|back|close|promoted`. A PositionTrace `snap ev=visit-start/visit-end` with the restored place.

## Gates
- UI test: book saved at place A, tap an Updates note at place B (behind A), "Back to Updates" brings back the sheet; reopen the book → lands at A.
- UI test or unit test: close the book mid-visit → saved place still A. Promote after N turns → saved place follows.
- No regression to the 0245 deep-link UI tests; Fast + ReaderIntegration pass.
- No change to normal open/close/position code paths when not in visit mode. Perf: no added cost on normal book open or page turns.
