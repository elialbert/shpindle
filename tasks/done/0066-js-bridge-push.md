---
id: 0066
title: Swift-to-web-view bridge - research a push bridge on a Readium fork, then build it if it pays off
owner: claude (Phase 1 spike; outcome PARTIAL → Phase 2a is task 0069)
depends-on: 0058 (instant book open, PR #62) and 0060 (tap and drag correctness, PR #63) should merge first; both touch the same probes
branch:
---

# 0066: a faster, less racy Swift-to-web-view bridge

Eli (2026-12-08): page turns and reader features feel slow and buggy because
of the web view. He approved this direction, but wants **research and
viability tests first, before committing to it**. Phase 1 is a go/no-go gate.
Do not start Phase 2 without a written "go" in the report and the
coordinator's sign-off.

## Background: the problem as we understand it

The app pulls state out of the web view with Readium 3.9's public
`navigator.evaluateJavaScript(...)`:
- `InkDisplayedPage.probeScript` (ink layer and line fit);
- `lineFitScript`;
- the restore script (`ReadiumReaderCoordinator+Restore.swift`);
- the selection-style and transparency scripts, sent as one-way JS strings;
- highlights through `apply(decorations:in:)`, which replaces the whole group
  on every call.

Suspected costs (these are hypotheses; Phase 1 checks them):
1. **Races.** `evaluateJavaScript` goes to whichever spread is current when
   the call arrives. A page turn or chapter load in between returns an answer
   about the wrong page.
2. **Latency.** Each call crosses into the WebContent process and waits behind
   any layout in progress. Several separate probes per turn add up.
3. **String-built JS.** Values interpolated into scripts risk escaping bugs,
   and the scripts share globals with the book's JS and with Readium's.

## The proposed design (what Phase 1 tests)

- A small patch to a fork of `readium/swift-toolkit` (BSD-3), pinned through
  SPM. It exposes a hook along the lines of "a spread web view was created or
  loaded", which hands the app the `WKWebView`.
- **Push, not pull.** An app-owned `WKUserScript` plus a
  `WKScriptMessageHandler`. After layout settles (`document.fonts.ready`, then
  `requestAnimationFrame`, on load, resize and page change), JS sends **one**
  message with everything the app needs: geometry, line fit and ink page info.
  Swift caches the latest state per resource.
- **Tagged messages.** Every message carries the resource href and a
  navigation generation number. Swift drops stale messages.
- For the queries that remain: use `callAsyncJavaScript` with typed arguments,
  awaitable promises and an isolated `WKContentWorld`, instead of string-built
  `evaluateJavaScript`.
- Diff highlights per resource instead of re-sending the whole group.

## Phase 1: research and viability (time-boxed, no product changes merged)

Deliver a report in `logs/` (the coordinator names the file) that answers:

1. **Baseline.** Using 0057's turn-timing method, measure how much of
   per-turn latency and main-thread time is bridge work (JS round trips,
   decoration applies) and how much is something else. If the bridge is a
   small share, say so: that is a "no-go" or a "smaller fix" result, not a
   failure.
2. **Race evidence.** Can you reproduce wrong-page probe answers, for example
   with rapid turns across a chapter boundary? Which open bugs or follow-ups
   in `NOTES.md` and recent tasks trace back to them?
3. **Fork feasibility.** Read Readium 3.9's navigator source:
   - Where are spread web views created?
   - What is the smallest patch that exposes them?
   - Does upstream already have, or plan, an equivalent hook? Check the
     issues, discussions and `main`. Fork policy (Eli 2026-12-08): fork at
     `elialbert/swift-toolkit`, one small commit per patch, no upstream PRs;
     coordinate with candidate 5 ("destination frame ready" hook) in the
     factory's Readium patch list so both share one fork commit.
   - Estimate the cost of keeping the fork rebased on Readium releases.
4. **Spike.** On a throwaway branch, build the smallest version that answers
   the question: the hook, one push message replacing the ink and line-fit
   probes, and href and generation tags. Measure it against the baseline on
   the simulator. List what needs a device run on the Air or phone.
5. **Risks:**
   - Readium internals that the patch relies on (spread reuse, preloading of
     neighbouring spreads, fixed-layout spreads);
   - content-world isolation versus scripts that must share Readium's world;
   - the effect on 0049, 0053 and 0056 behaviour (taps, no highlight flash,
     never saving an unreached position).
6. **Recommendation.** One of three, with the numbers behind it:
   - **go**: the full design below;
   - **partial**: for example, generation tags and combined probes on the
     public API only, with no fork;
   - **no-go**.

## Phase 2: build (only after an approved "go" or "partial")

Scope follows the Phase 1 recommendation. For "go":
- Pin vreader to the fork, with the patch kept small and documented (no upstream PR).
- Move every probe listed above to the push bridge, or to `callAsyncJavaScript`
  where a query is unavoidable.
- Diff highlight application per resource.
- Delete the old probe paths rather than keeping both.

## Acceptance

- Phase 1: the report has the baseline, spike numbers, fork-maintenance
  estimate and a recommendation. No product code is merged.
- Phase 2:
  - a before-and-after table of per-turn latency and main-thread time, using
    the 0057 method;
  - a test that fires a stale message (old generation or wrong href) and
    proves it is dropped;
  - the Fast and ReaderRender plans pass;
  - 0049, 0053 and 0056 behaviour is unchanged;
  - a device check on the phone that turns, ink, highlights and restore look
    right.
