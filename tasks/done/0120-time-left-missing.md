---
id: 0120
title: Time left never appears — find why; show after 2 pages, refresh every ~2 pages, "Estimating pace…" before
owner: claude-opus (worker vreader-0120)
depends-on:
branch: task/0120-time-left-missing
---

# 0120 — Time-left estimate missing on the phone

Eli (2026-12-10, phone, build 7d49fd44): "I've turned more than 5 pages with the setting on, but there's no reading estimate. See if you can figure out why. Make it 2 pages not five, have it update the estimate every couple pages, and show an 'estimating pace...' note beforehand."

0108 (#117) added the feature: `ReadingSpeedEstimator` / `ReadingSpeedTracker` / `ReadingSpeedStore`, wired in `ReadiumEPUBHost+PageMap.swift` (`timeLeftActive`, `configureTimeLeft`, `loadTimeLeftBookLength`), `+BottomChrome.swift` (`updateBottomChrome` → `speedTracker.relocated`), and `+Navigation.swift` (`turnStarted`/`turnEnded` in `installPageTurns`).

## 1. Root cause first (required, with evidence)
Find the real reason it showed nothing, prove it with a failing test, then fix it. Suspects, unverified:
- `timeLeftActive` also requires `settingsStore.epubLayout == .paged`. EPUB scroll mode was removed in 0001. A stored `.scroll` value (the global Display panel offered "Scroll" until 0118/#122; prefs sync from 0111 may bring `reader.page_layout` from another device) turns the feature off silently, while EPUB still renders paged. For EPUB, gate on the setting alone, not on the layout.
- Not every turn goes through `PageTurnDriver.turnPage`: e.g. tap zones, Readium's own swipe or keyboard paths, or a `linkHistory.isNavigating`/restore-cover early return. Those relocations are then not counted as turns.
- `bookChars` stays 0: `loadTimeLeftBookLength` runs only if `timeLeftActive` holds when it fires, and is not re-run when the setting flips on mid-book. Then `observe` bails every time.
- `readingProgress` comes from `ReadiumBottomChromeSeek.progress(from:previous:)`. It may be quantized so that a single page gives `chars == 0`, or it may be held during a seek.
- The 2 s minimum or the 1.5 s landing window drops real turns, e.g. if the relocation arrives after `probeDisplayedPageAfterTurn`.

Add DEBUG-only logging under os Logger category `TimeLeft`: sample accepted/rejected plus the reason, and turn/landing marks. Report which suspect(s) it was.

## 2. Behaviour changes (Eli)
1. **Show after 2 page turns**, not 5. `minSamples = 2`, counted from turns in this session or seeded from the stored per-book or global speed.
2. **Refresh every ~2 pages.** The displayed figure is recomputed after every second accepted sample, not on every relocation, so it doesn't jitter. It still updates immediately on jumps, because progress changed.
3. **"Estimating pace…"**: while the setting is on, the layout is paged, and there's no estimate yet, show that text in the time-left slot of the bottom chrome. Use the same styling, and an accessibility label of "Estimating reading pace". It disappears when the first figure arrives.

## Gates
- A unit test per root cause that fails on the old code.
- Estimator/tracker tests: shown after 2 samples, refresh cadence, and the "estimating" state.
- Fast plan green. Every xcodebuild runs via `guirun buildq`.
- Screenshots (sim, in /Users/sara/factory-wt/shots-0120/): one with "Estimating pace…" visible after open, one with "Xm left" visible after 2 turns. Turn pages ≥ 3 s apart.
- Report: root cause with evidence, then the changes. In "Phone check", list the steps Eli runs.
