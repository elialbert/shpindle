---
id: 0019
title: Faster iOS tests; prune tests for removed features; fix the 3 red tests
owner: claude
depends-on: vreader 0007 merged
spec: none
branch: task/0019-test-speed
---

# 0019 — Test speed and pruning

Owner request (Eli, 2026-12-06): "remove any tests we dont need. and figure
out how to speed them up in general". A full `scripts/run-tests.sh` run on
the Air now takes over 15 minutes, and three unrelated tests always fail, so
every worker run looks red.

## Wanted

1. **Measure first.** Record a baseline: wall-clock of a full run, split into
   build vs. test time, and the 20 slowest test classes (from the xcresult,
   e.g. `xcrun xcresulttool`). Put the numbers in the report.
2. **Prune tests we don't need.** Delete tests (and test-only fixtures/helpers)
   that cover code this fork has removed or will never ship: AI features
   (task 0009), highlights/notes (0014), scroll mode (0001), Android, WebDAV/
   OPDS/AI roundtrip harnesses, and anything else whose production code is
   gone or unreachable. Don't delete tests of code we still ship just because
   they're slow; make them faster or move them out of the default plan (see 4).
   List every deleted file with a one-line reason in the report. Also remove
   scripts in `scripts/` that only exist for removed features (e.g.
   `run-android-*`, `run-ai-roundtrip.sh`) if nothing else references them.
3. **Fix or quarantine the three always-red tests:** `DebugFixtureCatalogTests`,
   `RealDebugBridgeContextTests` (azw3), `DiagnosticsLevelStyleTests` (date-
   dependent). Fix if the fix is small and honest (e.g. inject a fixed date);
   otherwise delete if the feature is gone, or skip with a comment saying why.
4. **Speed up the loop:**
   - `scripts/run-tests.sh` gains a fast path: `build-for-testing` once into a
     fixed `-derivedDataPath` and `test-without-building` on reruns; a
     `--only <Target/Class>` flag passed through as `-only-testing`; reuse an
     already-booted simulator instead of booting/erasing one per run.
   - Turn on parallel testing in the test plan if the suite is safe to run in
     parallel (check for shared-state flakiness; leave it off for classes that
     aren't, via a separate serial plan or `-parallel-testing-enabled NO` for
     them).
   - Move genuinely slow integration/perf tests that we still want into a
     separate non-default test plan (`TestPlans/`), run in CI only if CI time
     allows; say which ones.
   - Check `.github/workflows` CI: apply the same savings there (caching
     DerivedData / SPM packages if not already), without weakening the
     required `ci` check.
5. **Document it** in `AGENTS.md` (Testing section): iterate with `--only`,
   run the full default plan once at the end, what the slow plan is for.

## Done when

- Full default run is green and measurably faster; report before/after
  numbers (build, test, total) and the CI run time before/after.
- `scripts/run-tests.sh --only …` and a rerun without rebuild both work.
- No test of shipped behaviour was deleted without a replacement.
