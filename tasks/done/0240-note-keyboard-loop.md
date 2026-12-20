---
id: 0240
title: Note editor keyboard never appears; dialog bottom bounces (regression, likely 0237)
owner: claude (worker vreader-0240)
depends-on: []
branch: task/0240-note-keyboard-loop
---

# 0240 Note keyboard never appears; the dialog bounces

## Why
Eli (2026-12-20, phone on 4.0.10 build 2113 = 8940eb45, EPUB): "i made a highlight. i went to
add a note just now. the note keyboard isn't popping up. i think it's related to the recent
fix in the area. instead, the bottom of the dialog is bouncing slightly, repeatedly. i can't
click in the dialog. clicking outside closes it, the keyboard pops up briefly, then
disappears."

Prime suspect: 0237 (#245, eab2f533) added `.ignoresSafeArea(.keyboard, edges: .bottom)` on
the reader root in ReaderContainerView (and in PDFReaderContainerView). The report says only
the highlight card path was tested; AddNoteSheet / AnnotationEditSheet / AnnotationThreadSheet
"rely on the shared container fix". The symptoms look like a keyboard show/hide feedback loop
(focus requested → keyboard frame change → layout → focus lost / view re-created → repeat),
with the dialog swallowing taps meanwhile.

Telemetry from the phone (prod diagnostics, 2026-12-20 UTC): highlight saved 16:36:05 and
16:36:54. Then 16:36:45–16:38:13: `selectionMenu` with requests=4, 10, 44 (requestToShown
4438 ms, mainCPU 1102 ms), 16, 7, and `anchorRoundTrip phasesMs.swipeForward` firing roughly
every second with no swipe perf line beside them. Nothing logs note-editor focus or keyboard
events, so the note flow itself is invisible in telemetry.

## Do
1. Reproduce on the simulator: highlight in an EPUB → add a note from each entry point
   (selection menu "Note", highlight card, highlights sheet edit, thread sheet). Also PDF.
   Find which one(s) loop and the actual cause (confirm or rule out 0237).
2. Fix the cause. Keep 0237's goal: the page under the note editor must not repaginate or
   move while the keyboard is up (its test must still pass).
3. Add a UI test that opens the note editor from the failing entry point and asserts the
   keyboard appears and typed text lands in the field and saves.
4. Add a telemetry line (log NOTICE) when a note editor gains/loses focus and when the
   keyboard shows/hides while the reader is open, rate-limited so a loop shows up as a count
   rather than a flood.
5. Check whether the selectionMenu requests=44 / repeated anchorRoundTrip lines are part of
   the same loop; if they are a separate issue, say so in the report (don't fix unrelated).

## Done when
- Note keyboard appears and stays from every entry point, EPUB and PDF; no bounce.
- 0237's page-doesn't-move test still passes; new test fails before the fix, passes after.
- Fast plan green.
