---
id: "0186"
title: Deflake lineFit typography test and run ReaderIntegration serially in the deploy gate
owner: claude (coordinator t1b)
depends-on: "0179"
branch: task/0186-deflake-linefit
---
# 0186: deflake testSettingsLineFitTakesTheBridgeOrTheShortPull; serial RI in the deploy gate

## Why
The deploy gate (render-then-deploy.sh on the mini) failed twice after #186 on ReaderIntegration
`ReadiumEPUBReopenTypographyTests.testSettingsLineFitTakesTheBridgeOrTheShortPull` (~10-11 s,
`XCTAssertFalse(run.usedBridge)` on the last pass, changeIgnoredLayoutPreference). The 0179 worker
showed it is a pre-existing timing flake: 4/8 failures on 7b0fd03d in one time window, 0/16 on
other commits including main. The gate log shows ReaderIntegration running on 3 parallel clones
although AGENTS.md says RI runs serially; extra load fits a timing flake.

## Scope
1. Make the test's last pass wait out late reflow/layout events from the previous font change
   (an explicit settle signal, not a sleep) before asserting `usedBridge == false`. Show it fails
   under load before the fix (e.g. run with parallel clones / CPU stress) and passes after.
2. Make the deploy gate and any plan/script that runs ReaderIntegration run it serially
   (`-parallel-testing-enabled NO` or equivalent), matching AGENTS.md.
3. Until fixed, list the test under Known flaky tests in AGENTS.md; remove it once fixed.

## Gates
- The test passes 10/10 alone and 5/5 inside a full serial ReaderIntegration run.
- Deploy gate log shows a single RI clone.
- Fast green.
