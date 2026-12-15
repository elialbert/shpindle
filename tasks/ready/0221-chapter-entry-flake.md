---
id: 0221
title: De-flake ReadiumChapterEntryWhileSettlingTests under full-plan load
owner: unassigned (Opus: WebKit timing)
depends-on: none
branch: task/0221-chapter-entry-flake
---

# 0221 De-flake the chapter-entry-while-settling test

## Why (Eli, 2026-12-14: "make the test less flaky first")
The phone deploy gate for main 1895761e (0218 merge, sync only) failed plan ReaderIntegration on
`ReadiumChapterEntryWhileSettlingTests.testEnteringAChapterWhileItSettlesSlidesOnceItIsShown()`:
`XCTAssertTrue failed - never entered the chapter while its spread was settling`
(ReadiumChapterEntryWhileSettlingTests.swift:51). It was the full 34-test plan right after
ReaderRender, with buildq having waited 204 s for cores. Run alone at the same commit it passed
5/5. The test and the chapter-entry code were last changed in c09d34f7 (0179 frame-ready signal)
and b318dc6e (#189 spread preload). So the test misses its timing window under load; the
product code is not known to be wrong.

## Work
1. Read the test and find what decides whether it "catches" the settling window. Make the test
   create the condition deterministically (e.g. hold the spread in its settling state with an
   existing seam or a test-only hook, or wait on the actual settling signal instead of wall-clock),
   rather than just widening a timeout. A test-only seam in the reader is fine if small and
   compiled into production as a no-op; say so in the report.
2. Keep what the test proves: entering a chapter while its spread settles slides once it is
   shown. Show that the hardened test still FAILS if that behavior is broken (temporarily revert the
   behavior locally, run, restore; don't commit the revert).
3. Prove it's stable under load: run the full ReaderIntegration plan (after ReaderRender, as the
   gate does) at least 3 times, plus the single test 10 times while another build holds cores
   (e.g. alongside a Fast run). All green.

## Done when
- Deterministic test; fail-when-broken check shown; load runs green; no product behavior change.
