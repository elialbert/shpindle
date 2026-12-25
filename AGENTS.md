# AGENTS.md — shpindle
Personal iOS reader (fork of VReader, Readium 3.9). One user. Syncs with Shpindex.

## Product scope (do not add features outside it)
- Formats: EPUB (Readium), PDF. Kindle files are converted by Shpindex (upload on import).
- Reading, highlights + notes, ink, TOC, search, on-device TTS.
- Shpindex: sign-in, position/highlight/ink sync, book download.

## Layout
- Shpindle/App, Models (SwiftData, current schema in Models/Migration),
  Services/{Readium,Ink,Shpindex,Search,Import,ShpindexUpload}, Views/.
- ShpindleTests (Swift Testing), ShpindleUITests (XCUITest).
- project.yml is the source of truth: run `xcodegen` after editing it.

## Build and test (Mac only)
- Build: scripts/run-tests.sh --build-only
- Fast tests (run before every push): scripts/run-tests.sh --plan Fast
- Fast and ReaderRender run in parallel by default: 3 simulator clones of
  TEST_UDID (PARALLEL=1 WORKERS=3; xcodebuild makes and removes them). Other
  plans and `--only` runs stay serial. PARALLEL=0|1 overrides.
- Fix rounds: `--only` the classes near the fix, then `--plan Fast`.
- Swift Testing runs one test at a time inside its runner (plan env
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1): some tests still time
  work on the main actor against the wall clock (0167 converted the debounce
  ones to `ManualSleeper`; dropping the env still flaked, see Known flaky
  tests). New debounces take a `DebounceSleep`; tests fire them, never sleep. XCTest classes are what spread over clones, so keep each
  slow XCTest class under about a minute (split it if it grows).
- Don't observe notifications that can be posted off main (UserDefaults,
  PersistenceActor saves) with `addObserver(..., queue: .main)`: the poster
  then waits for the main thread (this deadlocked the parallel run). Use
  `addMainActorObserver`.
- Fast leaves out the real-WebKit reopen classes (0171): `ReadiumEPUBReopen{Page,StaleFit,Cover,
  Typography,Resize}Tests`, `PDFReopenPageTests`, `ReadiumHighlightPageTurnTests`. They are the
  `ReaderIntegration` plan (`scripts/run-tests.sh --plan ReaderIntegration`, about 7 min, serial:
  3 workers saved only ~5%).
  A brief that touches reader open, reopen, position restore, pagination or highlight page turns
  must run `--plan ReaderIntegration` as well as Fast. A new test goes in Fast unless it needs a
  real WKWebView/PDFView reopen; then add its class to ReaderIntegration's `selectedTests` and to
  `skippedTests` in Fast and CI (otherwise it is in both plans).
- Full: --plan All (everything). UI flows: --plan Verification.
- Each worktree has its own DerivedData; do not share simulators.

## Readium
Readium 3.9.0 is vendored in `Readium/` (local package) and is ours to edit. Map, origin, JS rebuild
(`scripts/readium-js-build.sh`) and what was dropped: `Readium/SHPINDLE.md`. Same rules as app code
(tests, review). Don't run formatters over it wholesale.

## Rules
- Swift 6 strict concurrency; no new @unchecked Sendable.
- No new third-party packages. Prefer system frameworks.
- Tests assert behaviour, never read source files as text.
- SwiftData changes need a new SchemaVn + migration test.
- A few persisted ids keep the old "vreader" name (Keychain, defaults prefix,
  `vreaderLocatorData`, Shpindex `client_data`); PersistedIdentifierTests pins them.
- Untrusted input (books, server JSON): no force unwraps, bounded sizes.
- Debug-only code lives behind #if DEBUG.

## Known flaky tests
Re-run once before blaming your change. Add a line when a test fails and passes
on rerun with no code change; delete it when fixed. Format: test, symptom, last seen.
- `ShpindexDeviceLibraryTests.tapDownloadFailureAfterImportRestoresRemoteOnly`:
  failed once under load (~86) in parallel Fast. Last seen: 0163 (2026-12).
- `ReadiumEPUBReopenPageTests.testFontSizeChangeKeepsThePlaceNotThePageNumber`:
  failed once, passed on rerun. Runs in ReaderIntegration now (0171), not Fast.
  Last seen: 0251, "font 20.0: showed 40/87" (19 pages off) once at low load; then passed 3/3 alone
  and in a full ReaderIntegration run (2026-12-24).
- `Task0010ReadiumSelectionMenuTests.test_highlightColorTap_persistsHighlight_acrossReopen`:
  fails only in the parallel Verification plan. Last seen: 0163 (2026-12).
- `ReaderRenderReadAloudTests.testFollowAlongLandsOnTheSpokenTextWithUnevenLayout`: "Failed to
  determine hittability of readerBackButton" once in a ReaderRender run; class passed 6/6 alone.
  Last seen: 0184 (2026-12).
  0207 made `showReaderHUD` wait for the back button to become hittable instead of asking
  `isHittable` (which hard-fails when the app is busy); it passed 3/3 after, not 20/20, so keep the line.
- `ReaderRenderReadAloudTests.testRightToLeftBookStartsAtTheFirstWordsOnThePage` ("read aloud started
  at 0.0", anchor check passed): once in a parallel deploy-gate ReaderRender run on main 40326a78 at
  host load ~100; passed in two full ReaderRender runs after (0214). Offset 0 means no start
  candidate resolved. A suspect, not proven: the last location named another chapter than the
  page's words (bookmarks already treat that as stale). 0214 added a `startAnchor` recorder line
  that the failure message prints. Last seen: 0214 (2026-12-13).
- `ContentAnchorScriptTests.settleNeverPassesItsBudget`: measures wall time in JS (`ms < 142`), so a
  starved host can exceed it. Not seen failing; left as is by 0207 (a fix would loosen what it proves).
- `ReadiumEPUBReopenStaleFitTests.testStaleLineFitOnFirstPageIsCorrectedWithoutSlowRestore` and
  `ReadiumEPUBReopenCoverTests.testRestoreSlowerThanTheFallbackShowsOnlyTheSavedPage`:
  each failed in one parallel Fast run (another worker was building), passed alone. Last seen: 0170 (2026-12).

- `ReaderRenderGestureTests.testGesturesOverDecoratedPages` ("on the ink page"),
  `ReaderRenderFrameTests.testBackgroundRotationAndFontSizeKeepThePlace` (7 pages off during
  rotation) and `ReaderRenderEarlyTurnTests.testTurnsWhileTheNeighboursAreHeldLoadThemOnDemand`
  (tap-forward timeout): failed together once on iPhone 17 Pro in a parallel ReaderRender run at
  host load ~100; all passed alone (branch and main) and in a full rerun. Last seen: 0185 (2026-12).
  `testTurnsWhileTheNeighboursAreHeldLoadThemOnDemand` alone again ("timed out waiting for a tap
  forward to appendix.xhtml") in a parallel ReaderRender run at host load ~150; passed alone.
  Last seen: 0214 (2026-12-13).
  `testGesturesOverDecoratedPages` ("on the ink page", right after open) again in a serial class run
  at host load ~156 (0206); the class passed on the runs either side.
  `ReaderRenderGestureTests.testGesturesOverDecoratedPages` alone failed again in a parallel run
  with 0201 (deletion only), passed on rerun. Last seen: 0201 (2026-12-13).

- iPhone 16 sim (iOS 27.2) only: `ReaderRenderGestureTests.testGesturesOverDecoratedPages`,
  `ReaderRenderFrameTests.testBackgroundRotationAndFontSizeKeepThePlace` and
  `ReadiumEPUBReopenStaleFitTests` fail deterministically (also on the pre-change commit); all pass
  on iPhone 17 Pro, which the deploy gate uses. Use an iPhone 17 Pro sim. Last seen: 0175 (2026-12).

- `ReadingPerformanceTests.testTurnsRightAfterOpen` ("waiting for chapterTapForward") on main and
  `ReadingPerformanceTests.testSettings` (settings panel `waitForHittable`) on the branch: each failed
  once in a perf-run.sh run at host load 50-280 and passed in the other runs. Last seen: 0181 (2026-12).

- `ReaderRenderEarlyTurnTests.testTurnsAcrossTheChapterEdgeRightAfterOpenShowNoBlankPage` ("timed out
  waiting for a tap forward to appendix.xhtml") and
  `ReaderRenderOpenTests.testSavedPageIsTheFirstPageSeenAndComesUpQuickly` (hittability of
  readerBackButton): one each in two parallel ReaderRender runs on iPhone 17 Pro with another build
  queued; both classes pass alone. Last seen: 0200 (2026-12).

- `ReaderTapZoneRouterTests.test_dispatch_pagedWithNoneAction_postsNothing`: failed once (1.7 s, its
  siblings 0.001 s) in a parallel Fast run on a shared host; passed alone. Last seen: 0198 (2026-12).

- `ReaderRenderGestureTests.testEdgeTapOnALinkNeverAlsoTurnsThePage` (XCUnwrap of the link's touch
  points; once "the link tap hides the HUD"): failed in a parallel ReaderRender run at host load ~375
  (0183) and ~140 (0206, both symptoms, one per run); passed alone 3/3 on rerun. Again in a
  parallel ReaderRender run at host load ~150 ("timed out waiting for the link's touch points",
  after 0207's wait), passed alone. Last seen: 0214 (2026-12-13).

- `ReaderRenderReopenTests.testLaunchReopensTheBookLeftOpenMidParagraph` (one page early, 49/162 vs
  50/162 at font size 60): failed once in a parallel ReaderRender run at host load ~300, passed twice
  alone with no code change and in the next full parallel run. Last seen: 0205 (2026-12).

- `ReadingPerformanceTests.testChapterTurns` (`readerBackButton` not hittable after the centre tap
  that shows the HUD, before any turn): failed once in a perf-run.sh run at host load ~70-85, passed
  alone on rerun with no code change. Last seen: 0206 (2026-12).

- Seen with the width env removed (0167, so they depend on it):
  `ShpindexLibraryTests` (`modelListsPagesAndLinksTheCopyAlreadyOnThePhone`,
  `tapDownloadsVerifiesImportsLinksAndOpens`,
  `tapOnABookThatLooksReadableMidDownloadWaitsInsteadOfOpening`) and
  `XCUITestMockSpeechSynthesizerTests.speakCompletesWithDidFinish` (wall-clock mock).
  Last seen: 2026-12-12.

## Before any phone deploy (required while `ci` is off)
- Run scripts/deploy-gate.sh. It runs `--plan ReaderRender` then `--plan ReaderIntegration` and
  stops non-zero at the first failure; both must pass. ReaderRender checks what the
  reader shows on open, re-layout and return, and that touches on highlights,
  ink and links leave it responding. ReaderIntegration is the real-WebKit reopen classes.
  The factory's deploy script must call scripts/deploy-gate.sh, not run-tests.sh directly.
  deploy-gate.sh forces PARALLEL=0 for ReaderIntegration whatever the caller exports (0186).
- The tests read ReaderRenderRecorder's log (DEBUG only). Wait on its events,
  never sleep. An XCTExpectFailure there marks a known open bug.

## Verifying on simulator
- DebugBridge (DEBUG builds): see scripts/verify-*-debugbridge.sh.
- Screenshots go to logs outside the repo; never commit them.

## Merge gate
- Draft PR, CI green, cross-vendor review approve; coordinator merges.
- Task files live in the factory; follow the brief, report in the PR body.
