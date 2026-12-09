---
id: 0065
title: Tap-turn input latency, chapter-boundary turn wait, Display label clipping
owner: codex (coordinator t1b)
depends-on: 0061, 0063, 0064
branch: task/0065-turn-latency-label-clipping
---

# 0065 Smoother turns + Display sheet label clipping

## 1. Tap-turn input latency (measure, then fix)

Eli's phone perf log (2026-12-09, `ReaderPerformance`, see NOTES/0063 report):
in-chapter swipes 170–187 ms total with `inputToHandler` 50–90 ms; one
`chapterTapBackward` had `inputToHandler` **400 ms**. Find what sits between
the touch and the tap-zone handler on the EPUB reader (suspects: a tap
recognizer that must wait for a double-tap / link / text-selection recognizer
to fail; a `require(toFail:)`; a SwiftUI gesture with `count: 2` sibling;
Readium's own tap delay). Measure `inputToHandler` for tap turns (forward,
backward, at chapter edges) on a simulator using the existing trace, fix the
wait if it is ours and safe (single taps on links, highlights and the HUD
toggle must still work; double-tap gestures, if any exist, must still work or
be explicitly given up with a reason). Note `PageTurnDriver` measures drag swipes from touch-down but taps
from touch-up, so the two are different intervals: report tap and swipe
baselines separately (≥10 samples each, median and p90). Include the existing
deliberate 350 ms link grace (`ReaderTapObserver.swift` ~line 57, used in
`ReadiumReaderCoordinator+ImageViewer.swift`): it may explain the 400 ms
sample — say whether it fires on taps away from links and whether it can be
limited to taps that actually land on/near a link. Measure three cases
separately: taps away from links, taps near links, and taps when the link
cache is invalid (that path awaits JavaScript before dispatch). Done = tap-turn
touch-up→handler median ≤ 50 ms when not on a link, or a documented reason why
not.

## 2. Chapter-boundary turn wait

Chapter-boundary swipes take ~290 ms vs ~180 ms in-chapter; ~115 ms is
`readiumEnd` (note: `readiumEnd` is elapsed since operation creation;
attribute with `readiumEnd − readiumStart`), mostly Readium's fixed 100 ms
snapshot guard. Report handler→finish `totalMs` and input-inclusive latency
separately, before and after (≥10 samples, median/p90). Investigate
whether we can shorten or skip it without the flash/blank-page regressions
that 0058/#62/#67 fixed (ReaderRender plan must stay green). If the only route
is a Readium fork patch, stop and report options instead of forking.

## 3. Display sheet labels clipped at the corners (bug)

Eli (2026-12-09, phone 7c188328, after #71): "the corners of some labels in
that settings menu are getting cut off at the edges". Suspects: the new
header Reset buttons / "Reset to Automatic" text in section headers, slider-row
glyphs or the rounded slider container, section headers at the medium vs large
detent. Take simulator screenshots of the reader Display sheet at both
detents in light, dark and OLED themes, at default and at the largest
Dynamic Type size the app supports, with sliders both at default AND
moved off default (so the header Reset buttons show, including a nonzero Text
Brightness offset and the custom-background controls enabled), find every
clipped label and fix it
(padding / `fixedSize` / line limits, not shrinking text). Save before/after
screenshots outside the repo (per AGENTS.md), e.g.
`/Users/elialbert/factory-wt/logs/0065/`, and list their paths in the report.

## Out of scope
No phone installs or TestFlight from the worker.

## Done when
Fast plan and ReaderRender plan green on the Air; report has before/after
latency numbers for items 1–2 and before/after screenshots for item 3.
