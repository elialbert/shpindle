---
id: 0171
title: Move reopen/WebKit integration tests out of Fast into their own plan
owner: claude (worker vreader-0171)
depends-on: none
branch: task/0171-reopen-plan
---

Eli 2026-12-12 said "sure" to the 0163 report's option: the five EPUB reopen classes plus PDFReopen and
HighlightPageTurn (~400 s of real WebKit) move out of Fast. The goal is Fast at about 100 s.

## Do
1. Create a new test plan (e.g. `ReaderIntegration`) holding those classes, and remove them from Fast.
   Check the class list against the current tree, since #172–#176 touched it.
2. Run the new plan wherever ReaderRender runs before a phone deploy (render-then-deploy / deploy
   script in the repo), so every deploy still gates on them. Use the parallel defaults if it stays green, serial otherwise.
3. Check CI: if CI runs Fast, decide whether CI also runs the new plan. Keep CI time reasonable and say
   what you chose in the report.
4. Update AGENTS.md test guidance (which plan for what, and that briefs touching reader
   open/reopen/position must run the new plan) and the known-flaky list if it moves.
5. Fold in the #176 deferred P2: TTSLiveRateTests (~line 292) hangs rather than fails if `stop()` stops
   cancelling `rateApplyTask`. Poll cancellation with a bounded wait and assert before awaiting, then
   call `fireAll`.

## Acceptance
- [x] Fast timed 3x before/after (report the numbers); new plan green 2x.
- [x] Deploy script runs the new plan; a deliberately failing reopen test blocks the deploy (show it, then revert).
- [x] No test lost: the union of the plans' test lists before and after is the same (show the diff).
