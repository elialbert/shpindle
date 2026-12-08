---
id: 0062
title: Optional tiny haptic tap on page turn
owner: claude (coordinator t1b)
depends-on: 0058, 0060
branch: task/0062-page-turn-haptic
---

# 0062 Optional haptic on page turn

Eli (2026-12-08): "a configurable option for a teensy haptic buzz on page turn".

## What to build

- A reader setting **Haptic on page turn** (a toggle), **off by default**.
  Store it with the other reader settings (`ReaderSettingsStore`) and show it in the
  reader settings sheet next to the page-turn options. Global, not per-book,
  unless the existing per-book settings plumbing makes per-book the natural fit
  (say which you chose and why).
- When it is on, each **completed** page turn (swipe, tap zone, keyboard or
  hardware page turn, and chapter boundary turns) fires one very light haptic:
  `UIImpactFeedbackGenerator(style: .soft)` or `.light` at a low intensity
  (around 0.3–0.5), or `UISelectionFeedbackGenerator`. Pick the subtlest one that is
  still noticeable, and say which.
- No haptic for a cancelled or bounced swipe, for programmatic navigation
  (opening a book, restoring a position, jumping from the TOC, search or a
  highlight), or for scroll mode, unless scroll mode has a natural page notion.
- Keep a generator per reader and call `prepare()` ahead of turns, so the
  haptic adds no latency. **Page-turn smoothness is the top priority:** the
  haptic must not delay or block the turn animation (fire it on turn completion,
  off the critical path).
- Respect the system: haptics are already silent when the system setting is
  off, so no extra check is needed.

## Tests

- Unit test the settings store round trip and the default (off).
- Unit test the turn-completion → haptic decision with an injectable haptic
  sink: completed turns fire once, cancelled and programmatic turns do not, and
  the setting off means never.
- The Fast plan stays green.

## Only a device can confirm

Simulators have no haptics. List for Eli: the buzz is felt on swipe and tap
turns, it is subtle, it is absent when off, and fast repeated turns don't feel
laggy.
