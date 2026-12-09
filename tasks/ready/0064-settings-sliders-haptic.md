---
id: 0064
title: Haptic does nothing; slider reset-to-default; sliders steal vertical scroll
owner: codex (coordinator t1b)
depends-on: 0062
branch: task/0064-settings-sliders-haptic
---

# 0064 Haptic fix + reader-settings slider UX

Eli (2026-12-09, phone at d928cb7e): "i turned on haptic but its not working.
some other settings page tweaks- an intuitive way to reset default for the
sliders? and also if im scrolling up/down on that view and my thumb is near a
slider, it moves the slider even tho im trying to scroll. bad ux"

## 1. Haptic on page turn does nothing (bug, P1)

With Settings → Haptic on page turn ON, Eli feels nothing on page turns (EPUB).
Find out why and fix it. Suspects, check each and say which it was:
- The toggle never reaches the live reader: `ReadiumNavigatorRepresentable`
  sets `coordinator.pageTurnHaptic.isEnabled` only in make/update; does a
  settings change made from the sheet while the book is open trigger
  `updateUIViewController`, and is the value read from the right store?
- `PageTurnDriver` / the Readium delegate path never calls `turnCompleted()`
  for swipes (only for taps?), or calls it on a path the phone doesn't hit.
- The tap is too faint to feel: `.soft` at low intensity on an iPhone is often
  imperceptible. If so, use `.light` at ~0.6–0.7 or `UISelectionFeedbackGenerator`
  (still subtle; Eli asked for "teensy" but it must be felt).
- The generator is prepared/fired off the main actor or deallocated.
Add a unit test that proves a settings toggle while a reader is open turns
haptics on for the next completed turn (fake sink), and one per turn kind
(swipe, tap, chapter boundary) that a completed turn reaches the sink.

## 2. Reset a slider to its default

Reader settings sliders (`SettingsSliderRow`: font size, line spacing; also the
background-opacity `Slider` in `ReaderSettingsPanel`) need an intuitive reset.
Do: **double-tap the slider row resets it to the default**, plus a small
visible affordance: when the value differs from default, show a tappable
"Reset" (or `arrow.counterclockwise` glyph) in the row's header/label line;
hidden at default. Light haptic on reset. Defaults come from the existing
model defaults (`TypographySettings` etc.), not new constants. The
Text Brightness row (also a `SettingsSliderRow`) is included: its existing
"Reset to Automatic" button becomes the same reset affordance (offset 0), so
all sliders reset the same way; keep "Automatic" in its wording. VoiceOver: add
an accessibility action "Reset to default". Owner-may-flip: the exact affordance.

## 3. Sliders steal vertical scroll (bug)

`SettingsSliderRow` uses `DragGesture(minimumDistance: 0)` (line ~281), so a
vertical scroll that starts on a slider moves the slider. Fix so that:
- A drag that is mainly vertical scrolls the sheet and never changes the value.
- A drag that is mainly horizontal moves the slider (decide direction after a
  small slop, ~8–10 pt; a tap on the track may still jump to that spot only if
  it ends without vertical movement).
- Same behaviour for every slider in the reader settings sheet (replace or
  wrap the native `Slider` for background opacity if needed).
Unit-test the direction decision as a pure function. Ignoring vertical updates
is NOT enough if the row's gesture still consumes the touch: the sheet must
actually scroll. Verify with a UI test that a vertical drag starting on a
slider both moves the sheet (an element's frame changes) and leaves the value
unchanged; if automation is unreliable, say so and give the exact manual check
for Eli.

## 4. Default night text brightness ~15% brighter

Eli (2026-12-09): "the brightness control. i like that it can go so dim but
make the default slightly 15% brighter". This is the dark/OLED **Text
Brightness** section (`ReaderSettingsPanel.textBrightnessSection`,
`ReaderThemeV2.epubTextColor`): the automatic curve runs 80→180 grey with
offset ±40. Make the automatic (offset 0) shade ~15% brighter at every
screen brightness (e.g. endpoints 80→92, 180→207), and **keep the dimmest
reachable value unchanged** (offset −1 at minimum screen brightness must still
give 40), e.g. by making the negative offset scale larger than the positive.
Existing users' saved offsets keep working (no migration needed; the curve
just shifts). Update the existing colour tests; add one for the unchanged
minimum. "Reset to Automatic" keeps meaning offset 0.

## 5. Display sheet expands upward

Eli (2026-12-09): "if i pull up on the display menu, it should be able to
expand up so i can see more". The reader settings sheet
(`ReaderContainerView` `.sheet(isPresented: $showSettings)`, ~line 381) is
pinned to `.presentationDetents([.medium])`. Make it `[.medium, .large]`, and
use `.presentationContentInteraction(.resizes)` so pulling up on the content
grows the sheet to large before the list scrolls. Check it still opens at
medium, keeps the drag indicator, and works with the item-3 slider gestures
(a vertical drag starting on a slider resizes/scrolls, never moves the value).

## Out of scope
Page-turn latency / chapter-boundary guard (separate task). No phone installs
or TestFlight from the worker.

## Done when
Fast plan green on the Air, report says which haptic cause it was, and the
behaviours are covered by tests. A fake sink proves delivery, not feel: the
report may say "delivery verified; perceptibility pending device check" and
must list the phone checks for Eli (toggle live in an open book, tap turn,
swipe, chapter-boundary turn).
