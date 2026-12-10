---
id: 0112
title: Test infra — local runs vs CI on the mini, copy-logs test, CI plan gap, stale task files
owner: claude-sonnet (worker vreader-0112)
depends-on: 0109
branch: task/0112-test-infra
---

# 0112 — Test infra tidy (retro 2026-12-10 item 2 + leftovers)

The mini is the only build host. CI (`.github/workflows/ci.yml`, self-hosted runner on the mini) and workers' local `scripts/run-tests.sh` runs share it. Both already go through `buildq` (2-slot queue), but simulators, DerivedData and the debug-scheme approval are not coordinated between the two.

## Wanted
1. **Local runs vs CI.** Find out what actually collides when a worker's `run-tests.sh` and a CI job run at once (shared simulator names/UDIDs, `simctl` boot/erase, DerivedData paths, `vreader-debug://` scheme approval, temp files). Fix each collision you can show, e.g. a per-run simulator name and DerivedData path, or one shared `flock` around the part that must not overlap. Don't serialise whole runs if `buildq` already bounds them. Write up what you found in the report.
2. **run-tests.sh watchdog (NOTES 0019 P3):** the post-boot query watchdog runs outside job control and signal cleanup; cancelling can leave a `sleep` child or a temp file. Fix it.
3. **SettingsRootTests copy-logs UI test**: workers report it failing on origin/main. Verify on main. Fix the test or the code. Then check whether it is in the CI plan; if not, say why.
4. **CI plan coverage gap:** list which UI/unit test classes are in neither the CI plan nor Fast (the Verification plan has stale entries). Add the cheap, stable ones to the CI plan and drop entries for deleted tests. Keep CI time within ~10% of today's (report before/after).
5. **Stale task files:** `tasks/doing/` on main still holds 0102–0107, which have all merged. `git mv` them to `tasks/done/`. Leave any for tasks that are still in flight (0109, 0111) where they are.

## Constraints
- Don't change app behaviour except to fix item 3.
- Don't change the 2-slot `buildq` itself (it lives outside the repo, in `~/.local/bin`). If it needs a change, describe it in the report.
- Every xcodebuild goes through `guirun buildq`.

## Gates
- Fast plan passes. CI is green on the PR.
- Show items 1–2 working: start a CI-like run (`scripts/run-tests.sh --plan CI`, or however CI invokes it) and a local Fast run concurrently, and both pass. Include the timings.
- Then cancel a run mid-boot. No `sleep` child or temp file is left behind.

## Report
Usual `.task-report.md`: Changes / Gates / Tests / collisions found / CI time before-after / follow-ups.
