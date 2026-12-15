---
id: 0225
title: De-flake ReaderRenderMemoryTests PDF HUD wait
owner: claude (worker vreader-0225)
depends-on: none
branch: task/0225-pdf-memory-flake
---

# 0225 De-flake `ReaderRenderMemoryTests.testAClosedPDFReaderIsFreedAndAnOpenOneHoldsOneView`

## Why (2026-12-15)
The phone deploy gate on main a4b805d7 failed on this test only (ReaderRender plan, 64.8 s):
`XCTAssertTrue failed - HUD` at ShpindleUITests/Reader/ReaderRenderMemoryTests.swift:56,
i.e. `showReaderHUD(..., timeout: 20)` after the PDF opens. Alone on the mini under load it fails
about 1 in 4-5 (4/5 passes, plus 1 failure in an uncounted earlier attempt). The memory assertions
themselves never failed. Test added in 0205 (b7ad8dd1), last changed in #214 (e7fc642e).
Same playbook as 0221 (Eli 12-14: "make the test less flaky first").

## Work
- Find why the HUD does not show within 20 s on a loaded host (tap lands before the PDF view is
  interactive? HUD toggled twice? tap swallowed by a gesture recogniser during load?). Wait on the
  event that makes the HUD tappable instead of a longer timeout; keep the test proving what it
  proves (a closed PDF reader is freed, an open one holds one view/document).
- Show it still fails when the behaviour is broken (e.g. reintroduce #214's double view), revert.
- No product change unless the root cause is a product bug (then say so in the report).
- Add nothing to Known flaky tests unless the fix is impossible.

## Tests
- The test alone 10x on the mini under load; the full deploy gate (scripts/deploy-gate.sh) 2x green.

## Done when
Deterministic, fail-when-broken shown, gate green.
