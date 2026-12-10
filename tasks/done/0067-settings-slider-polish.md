---
id: 0067
title: Settings slider polish + tap-to-turn input lag
owner: claude (coordinator t1b)
depends-on: —
branch: task/0067-settings-slider-polish
---

# 0067: settings slider polish and tap-turn input lag

Follow-ups from the reviews of #71 (0064) and #73 (0065), plus one phone
perf finding. Bug-fix/smoothness work; no new features.

## Scope
1. **Slider track-tap lag (#71 P2).** A tap on the slider track waits ~0.3 s
   for the double-tap-to-reset recognizer to fail. Make a single tap respond
   immediately (e.g. handle the tap on touch-up without a failure
   requirement, and treat a second tap within the window as reset), keeping
   double-tap reset working.
2. **Pan direction (#71 P2).** Decide horizontal vs vertical drag from
   translation (with a small slop), not velocity.
3. **VoiceOver (#71 P2).** The accessibility element must keep the same
   structure whether or not the value is at its default (one adjustable
   element: label, value, increment/decrement; reset as a custom action).
4. **Label clipping leftovers (#73 P2s).** Apply the same no-truncation
   fix to the value text in the vertical `SettingsSliderRow` variant, and
   audit every other label in the Display/typography settings panels at the
   largest Dynamic Type sizes; fix any that clip. Extend the 0065 UI test to
   assert value text too, using waits instead of bare `.exists`.
5. **Chapter tap-backward input lag (phone perf log 2026-12-09).** One
   `chapterTapBackward` showed `inputToHandler` 400 ms vs 50–90 ms for
   swipes. Find out whether the reader's tap-to-turn recognizer waits on a
   double-tap or link recognizer to fail; if so, remove that wait without
   breaking link taps, double-tap, or text selection. Measure before/after
   with the existing `ReaderPerformance`/`PageTurnTrace` instrumentation on
   the simulator. If the cause is not clear, report findings and change
   nothing.

## Out of scope
- The Release web-frame probe / JS bridge (task 0066).
- Haptics (Eli's phone check decides).

## Done when
- Fast plan green (the pre-existing `testSettingsPanelAccessibilityAudit`
  failure on main may remain; note it), plus the settings UI tests.
- Report lists before/after for items 1 and 5.
