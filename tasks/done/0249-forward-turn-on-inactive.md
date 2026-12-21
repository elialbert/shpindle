---
id: 0249
title: Page jumps forward one page as the app goes inactive (regression in 4.0.20?)
owner: claude (worker vreader-0249)
depends-on: []
branch: task/0249-forward-turn-on-inactive
---

# 0249 Forward page turn as the app goes inactive

## Why
Eli (2026-12-21): "just now- did i page forward, accidentally?" No, he didn't. The PositionTrace telemetry shows three page turns that no gesture caused, all on 4.0.20 (build 2123, 0247 visit mode, #256), in one EPUB. Each is:
- `turn src=unknown stack=ReadiumReaderCoordinator.navigator<protocol witness for ReadiumNavigator.Na<<`
- exactly one page forward within the same chapter (e.g. prog 0.913 → 0.957, 0.214 → 0.286);
- `app=inactive`, within ~100 ms of `snap ev=background` (locking the phone or leaving the app). It happened at 21:07:51Z, 21:11:38Z and 21:42:29Z.

The background snap records the advanced page, so the wrong place is saved and synced. Eli then swiped back after returning.

Builds before 4.0.20 (4.0.14 to 4.0.19, about 40 background events since 0242's telemetry shipped) logged no `src=unknown` turns. 4.0.20 logged 3 in about 20 background events. Prime suspect: something added in 0247 (`ReaderVisit`, `ReaderVisitPill`, the visiting-flag plumbing in `ReadiumEPUBHost` / `ReadiumEPUBReaderViewModel`, scenePhase observers, the pill moving into the top chrome). The deep-link opener's re-post loop from 0245 and safe-area/viewport changes on resign-active are other candidates. Eli was NOT in a visit at the time, as far as we know; check whether a stale visit/link state could still be acting.

## What
- **Find the root cause.** Reproduce on the sim: open an EPUB mid-chapter, send the app inactive/background (lock via simctl, the app switcher, Control Center pull-down), and check for a forward `locationDidChange`. Bisect against 4.0.19 (8f1e1e82) if needed.
- **Fix the cause.** Don't mask it by ignoring position changes while inactive, unless that turns out to be the actual right fix; if so, explain why.
- **Telemetry:** stamp whatever caused it, if it's a legitimate programmatic move, so it isn't `unknown`.
- **Regression test:** a UI or integration test that backgrounds or locks mid-chapter and asserts the page and saved position are unchanged on return.

## Gates
- Root cause written up in the report, with evidence.
- New regression test fails before the fix and passes after.
- Fast + ReaderIntegration pass; the 0247 visit UI tests still pass.
