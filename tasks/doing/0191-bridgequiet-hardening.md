---
id: "0191"
title: Harden bridgeQuiet, run-tests watchdog and deploy-gate tests (follow-ups from PR #188 review)
owner: claude (coordinator t1b)
depends-on: ""
branch: task/0191-bridgequiet-hardening
---
# Follow-ups from PR #188 review (agy, all P2)
1. Reader.bridgeQuiet() (ReadiumEPUBReopenPageTests.swift): waitUntil does not throw on timeout, so a nil latest() can spin 20x60s (> 900s watchdog). Guard `guard let sample = latest(), sample.generation >= generation else { return }` after waitUntil; compare instance + mutationCount like ReaderBridgeMessage.hasLayoutChange(since:).
2. Add a run-tests-watchdog.test.sh case for RETRY_TESTS unset/0 vs 1; clarify run-tests.sh comment (deploy-gate.sh does not set RETRY_TESTS itself, render-then-deploy.sh does).
3. deploy-gate.test.sh lines 29-31: chmod +x "$T/run" and assert exit 0.
