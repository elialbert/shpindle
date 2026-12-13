---
id: "0196"
title: Bookmark pairing edge cases (canonical resource compare, accessibility turns)
owner: claude (coordinator t1b)
depends-on: "0187"
branch: task/0196-bookmark-pairing-edge-cases
---
# 0196: PR #199 round-2 P2 follow-ups

From logs/vreader-pr199-review-fixes.md (Codex round 2), both P2, triaged under the 2026-12-11 round cap:
1. `ReadiumReaderCoordinator+Bookmarks.swift` `textPairing` / `sameResource` compares the live `window.location.pathname` to the locator href by suffix, so `Part/ch1.xhtml` aliases `ch1.xhtml`. Compare canonical publication-relative hrefs (strip only the known serving base). Unit test with two same-named files in different folders.
2. Readium `EPUBNavigatorViewController.accessibilityScroll` turns pages without going through `PageTurnDriver`, so `requestSerial` is not bumped and a bookmark-jump correction can override a VoiceOver turn. Add a request hook (delegate/callback before navigation, not on locationDidChange, which would also count the jump's own relocation) that calls `noteExternalNavigation()`. Unit test that the hook bumps the serial.
Each fix needs a test. Run targeted tests + Fast.
