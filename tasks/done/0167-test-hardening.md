---
id: 0167
title: Test hardening: clock-injected debounce tests, known-flaky list, reopen-test record fix
owner: claude (worker vreader-0167)
depends-on: 0163
branch: task/0167-test-hardening
---

Follow-up to 0163 (#172, parallel test plans). Parallel Fast runs depend on
`SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1` because 18 Swift Testing tests time debounces on
the main actor and fail when it is starved (list in the 0163 report: e.g.
`TTSLiveRateTests.unrelatedDefaultsWrite_doesNotDelayTheRestart`, SearchViewModel,
ReaderPositionService, PDF position-save debounces). If Xcode drops that experimental variable,
they flake again.

## Do
1. Make those 18 tests independent of wall-clock timing: inject a clock/scheduler (or an explicit
   "flush" hook) into the debouncers they exercise, so the tests advance time deterministically.
   Production behaviour unchanged.
2. Then check whether Swift Testing can run in parallel inside its runner (drop the width=1 env
   from Fast/CI/All). Keep the env if it still flakes or gains nothing; report the numbers.
3. Add a "Known flaky tests" section to vreader AGENTS.md: each entry has a test name, its symptom, and when it was
   last seen. Seed it with `ShpindexDeviceLibraryTests.tapDownloadFailureAfterImportRestoresRemoteOnly`
   (failed once at load ~86, 0163), `ReadiumEPUBReopenPageTests.testFontSizeChangeKeepsThePlaceNotThePageNumber`
   (failed once on 0158 r2), and
   `Task0010ReadiumSelectionMenuTests.test_highlightColorTap_persistsHighlight_acrossReopen` (parallel
   Verification only). Fix any that are cheap to fix instead of listing them.
4. P3 from #163: in the reopen tests (now split into several classes), `.last { !$0.afterPreferences }` picks the
   watch-triggered refit, not the held generic run; capture the generic run's record instead.

## Acceptance
- [ ] Each converted test still fails when its debounce is broken (show one red-first example).
- [ ] Fast green 3x in a row at the default PARALLEL=1 WORKERS=3, with or without the width env as decided in 2.
- [ ] No production behaviour change (debounce intervals identical).
