---
id: 0069
title: Reader push bridge (0066 Phase 2a) - public-API JS push for line fit and open/restore settle
owner: codex (coordinator t1b)
depends-on: 0066 Phase 1 (spike reports, kept outside the repo; the coordinator copies them into the worktree as .phase1a-report.md and .phase1b-report.md)
branch: task/0069-reader-bridge-phase2a
---

# 0069: reader push bridge, Phase 2a

Eli approved Phase 2a on 2026-12-08. The 0066 spike measured a
**PARTIAL** result:
- build a push bridge through Readium's **public** API: the
  `EPUBNavigatorDelegate` `setupUserScripts` hook, plus a
  `WKScriptMessageHandler` in an isolated `WKContentWorld`;
- **no Readium fork** (that would be Phase 2b, out of scope).

What the bridge buys:
- **R3 line fit.** Settings changes measure in about 60–100 ms instead of
  660–770 ms. On rotation, the current pull probes a discarded web view,
  times out at 1.5 s and measures nothing (0/4). The push measures
  correctly.
- **Open/restore settle (R4–R6).** The settle signal arrives about
  270–440 ms earlier than the 100 ms stable-layout polls.

R1 (the after-turn ink probe) is **not** in bridge scope. The spike found no
retry tail. Keep the single-shot pull and just add a timeout (item 4).

## Scope

1. **Bridge core (production code, not DEBUG-only).**
   - `ReaderBridge` JS and a Swift `ReaderBridgeState` plus runtime, as in
     the spike:
     - message tags: href, gen, seq, plus a per-document random `iid`;
     - seq is keyed on `iid`, not on the web view (risk 1); cap the map;
     - `load` is exempt from the stale-gen drop (risk 2);
     - JS re-posts on `setGen` (risk 3);
     - new documents learn the current gen from a `__vrGenSeed` user-script
       prefix (risk 4);
     - triggers are a ResizeObserver, a MutationObserver on `<html>`
       attributes (risk 5) and `document.fonts.ready`, coalesced with a
       double `requestAnimationFrame`;
     - one combined metrics message.
   - Install it through `setupUserScripts` in its own content world.
     Register the handler through a weak proxy, and hold the latest message
     per web view with weak keys, so recreated spreads never retain the
     coordinator (risk 10).
   - Put it behind a feature flag: default on in DEBUG, off in release for
     the first TestFlight build. Every consumer keeps its pull path as the
     fallback.
   - Unit tests:
     - the spike's cases: stale gen dropped, `load` exempt, duplicate seq
       dropped, `iid` reload resets seq correctly, map cap, malformed
       message ignored;
     - `setGen` re-post ordering;
     - an instance-reload case.
2. **R3 consumer.**
   - `refitLines` waits for a pushed metrics message instead of the fixed
     delay. The message must match three things: gen ≥ the bump, the
     current width, and the on-screen web view.
   - Keep the pull as the fallback with the existing timeout. Add an
     href/webView check to the pull path.
   - Rotation:
     - accept the first metrics message from the *current* on-screen
       spread at the current width;
     - re-resolve the on-screen web view per message, because Readium
       recreates spreads on rotation and on settings changes;
     - never use a fixed 1.5 s probe against a web view captured at the
       start of the wait.
   - Gates (simulator on the Air):
     - settings/fontSize `lineFitMeasured` ≤ 150 ms;
     - rotation line fit is measured 4/4 and applied before `reveal`.
3. **Open/restore (R4–R6).**
   - Replace the 100 ms stable-layout polls and the fast-path probe with a
     `bridge.next(...)`-style await. It waits for the on-screen web view to
     send `scrollend` or `load` with the expected href, then checks
     progression. Fall back to the current polling on timeout.
   - Gates:
     - `reveal` arrives at least 250 ms earlier on openSame and on
       openDifferent;
     - no wrong-page reveals in the 0061 UI tests.
4. **Cheap fixes (independent of the bridge flag).**
   - Give `probeDisplayedPage` (R1) an `evaluate` timeout.
   - Fix R2's decode fallback so it never pairs a mismatched href.
   - Make `probeWebFrame` single-flight.
5. **Measurement.**
   - Keep the bridge counters (`b*`) in `PageTurnTrace.extras`, DEBUG only.
   - Do **not** ship the spike's shadow pull, which doubles round trips
     (risk 7).
   - Measure preload message volume on a book with at least 10 spine items
     (risk 8). The per-turn handler cost must stay under 1 ms.
   - Report before/after numbers for line fit, rotation and open (0057 turn
     bench, 0061 traces). Absolute times on a loaded Air are noisy, so
     compare like with like (risk 9). The phone pass is the coordinator's
     job after merge.

## Not in scope

- The Readium fork, or any change to the Readium package.
- Moving R1 to push.
- Diffing highlight decorations (a separate follow-up).

## Done when

- Fast plan green, full build green.
- The new unit tests pass.
- The R3 gates and the open/restore gates are met, or the report explains
  each miss with numbers.
- The flag defaults are as above.
- `.task-report.md` has the before/after table.
