# Readium in Shpindle

This directory is the Readium Swift Toolkit, vendored as plain source and built as a local
Swift package (`project.yml`: `packages.Readium.path: Readium`). App imports are unchanged
(`ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator`).

## Origin
- Upstream: https://github.com/readium/swift-toolkit
- Tag `3.9.0`, commit `de07026e9f825a5791f27a7ac4cd6bb1a784ab8d`
- Copied in task 0175 with no code edits. Only `Package.swift` was trimmed (dropped targets
  and their dependencies removed) and the unit tests were removed.

## Licence
BSD-3-Clause, Copyright Readium Foundation. `Readium/LICENSE` is kept and the source headers are
untouched. `THIRD_PARTY_NOTICES.md` in the repo root still carries the notice shown in Settings.

## Ownership
We own this fork. There is no upstream tracking and no plan to merge upstream releases. Edit
freely, and follow the repo rules in `AGENTS.md` (tests, review, Swift 6 concurrency). Note
behavioural edits in the commit message; this file does not need a changelog.

## Layout (main files)
- `Package.swift`: products `ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator`; internal
  target `ReadiumInternal`.
- `Sources/Shared`: Publication/Locator/Manifest model, `Resources`/`Fetcher` toolkit, ZIP and
  HTTP assets. `Shared/OPDS` is only the OPDS *model types* Shared needs; the OPDS parser was dropped.
- `Sources/Streamer`: `PublicationOpener.swift`, `Parser/EPUB` (OPF/NCX/nav parsing), `Parser/PDF`,
  `Assets` (resources shipped with the parser).
- `Sources/Navigator`:
  - `EPUB/EPUBNavigatorViewController.swift`: the EPUB navigator (paging, locations, decorations).
  - `EPUB/EPUBSpread.swift`: which resources form a spread; `EPUBSpreadView.swift`: shared
    WKWebView host, JS bridge, load/scroll handling.
  - `EPUB/EPUBReflowableSpreadView.swift` / `EPUBFixedSpreadView.swift`: reflowable and
    fixed-layout spread views (spread load timing, position restore live here).
  - `EPUB/EPUBViewportAndLocationCalculator.swift`, `EPUBNavigatorViewModel.swift`,
    `WebViewServer.swift`, `HTMLDecorationTemplate.swift`, `EPUB/Preferences` (reader settings).
  - `EPUB/Assets`: HTML shells for fixed layout, and `Static/` (ReadiumCSS, fonts, and the
    **built** JS in `Static/scripts`).
  - `EPUB/Scripts`: the JS source (see below). Excluded from the SwiftPM target.
  - `PDF`, `TTS`, `Decorator`, `Input`, `Preferences`, `Viewport`: PDF navigator, speech, highlight
    decorations, gestures, shared settings.
  - `Audiobook`, `CBZ`: kept because they are inside the Navigator target; unused by the app.
- `Sources/Internal`: small helpers shared by Shared and Navigator.

## Shpindle edits
- Task 0173, content anchors: `Sources/Navigator/EPUB/ContentAnchor.swift` (public
  `ContentAnchor`, `ContentAnchorCheck`) and `Assets/Static/scripts/readium-anchor.js` (hand-written,
  not part of the webpack build; `scripts/readium-js-build.sh` leaves it alone).
  `EPUBReflowableSpreadView` injects the script, places a locator's
  `locations.shpindleAnchor` from the live layout during the spread load and in `go(to:)`, keeps
  it sticky through relayouts until a turn, drag, jump or selection autoscroll, and replaces
  upstream's fixed 0.2 s + 0.3 s sleeps in `spreadDidLoad` with "fonts ready + two stable
  frames" (bounded at 1 s).
  `EPUBNavigatorViewController` attaches the anchor to every reported location and adds
  `settledContentAnchor()` and the `didCheckContentAnchor` delegate callback.
- Task 0173, `Scripts/src/utils.js` `snapOffset`: uses the live `window.innerWidth` (the cached
  `viewportWidth` is 0 until an animation frame runs, so a progression restore in a hidden spread
  snapped to NaN and opened on page 1). Bundles rebuilt with `scripts/readium-js-build.sh`.
- Task 0184, selection messages: `Scripts/src/throttle.js` `selectionThrottle` replaces the 50 ms
  trailing-only debounce on `selectionchange` (`utils.js`): a new selection posts at once, a drag
  posts every 50 ms and its final state 50 ms after it stops. Exposed as
  `readium.selectionThrottle`, and the bundle as `ReadiumPageScripts.reflowable`, for tests.
- Task 0177, open trace (DEBUG only, active only with `SHPINDLE_PERF_LOG`): `OpenBenchmark` in
  `EPUBSpreadView.swift` and its marks in `EPUBNavigatorViewController.initialize()` (positions),
  `EPUBSpreadView` (WebView allocation, provisional navigation, spread loaded, showSpread),
  `EPUBReflowableSpreadView` (load call, layout/scroll settle) and `WebViewServer` (document
  request/served). Formerly `scripts/perf-readium-open.patch` (task 0063).
- Task 0178, neighbour preload: `Sources/Navigator/Toolkit/SpreadLoadQueue.swift` (load order:
  current, following, preceding) drives `PaginationView`. With
  `Configuration.holdsNeighbourPreloadUntilReleased` the first load holds the neighbours until the
  host calls `releaseNeighbourPreload()`. The app leaves the hold off (it slowed the first
  chapter-edge turn after open with no open-time gain on the simulator) but calls the release at
  reveal, so turning it on is one line in `ReadiumNavigatorRepresentable`. A turn to a spread
  not loaded and shown yet loads it first (`PageView.waitUntilShown()`, finished when
  `EPUBSpreadView.showSpread()`'s fade completes, the same moment as 0179's `isSpreadShown`, or by
  `clear()` since a removed spread never shows) instead of sliding to a transparent page. A spread
  that will never load (cleared, or a failed navigation, `didFail`/`didFailProvisionalNavigation`)
  also releases pending `go(to:)` calls, fixed layout included, and `waitUntilShown()` returns
  false; the turn is bounded by `PaginationView.onDemandLoadTimeout` (10 s) and the caller's
  cancellation, and a failed or abandoned turn returns false and keeps the current page. Removing
  the pagination view stops its load loops and drops the queue. The hold is released only once the
  host asked for it *and* the current spread is shown. As upstream, several
  load loops may pop the queue (the open loads its current and next spread at once, which measured
  faster than one at a time); a loop skips a spread another loop is loading to the same place.
  `PaginationView` and its protocols are `@_spi(ShpindleTesting)` public for the app's tests, so
  the navigator's delegate conformance moved to a private adapter.
- Task 0185, prewarmed web views: `Sources/Navigator/EPUB/EPUBWebViewPool.swift` (public
  `EPUBWebViewPool.prewarm()`/`drain()`, internal `ForwardingSchemeHandler`). WebKit starts a
  WebContent process when a WKWebView is created; `EPUBSpreadView.init` takes a pooled view (its
  scheme handler forwards to the navigator's `WebViewServer`) and only builds a new one when the
  pool is empty. The app prewarms when the library appears. `prewarm()` also starts WebKit's Network
  process. `WebView.editingActions` is now an optional `var` (set when a spread takes the view).

## Third-party packages (still pinned SPM remotes)
CryptoSwift, Zip, DifferenceKit, ReadiumFuzi, ReadiumZIPFoundation, SwiftSoup. Versions are
resolved in `Shpindle.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
Readium's own libraries are no longer fetched from github.com/readium for Readium itself, but
Fuzi and ZIPFoundation (Readium's forks) are still fetched from github.com/readium.

## Rebuilding the JS
Sources: `Sources/Navigator/EPUB/Scripts/src` (webpack + babel). Output (committed):
`Sources/Navigator/EPUB/Assets/Static/scripts/readium-*.js` (+ `.map`).

    scripts/readium-js-build.sh

Needs node and corepack (pnpm 8.15.1 is pinned in `package.json` and fetched by corepack on
first run, so the npm registry must be reachable). It runs `pnpm install --frozen-lockfile`,
eslint, and webpack. On 3.9.0 the rebuild reproduces the committed bundles byte for byte. A
normal app build does not need node.

## Dropped from upstream
- Targets: `ReadiumLCP`, `ReadiumOPDS`, `ReadiumAdapterGCDWebServer`, `ReadiumAdapterLCPSQLite`
  (and the GCDWebServer and SQLite.swift dependencies).
- `Tests/` (all upstream unit tests and their 14 MB of fixtures; they would slow our plans and need their
  own test targets). Get them from the 3.9.0 tag if you want them back.
- `TestApp/`, `Playground/`, `docs/`, `BuildTools/`, `Support/` (CocoaPods/Carthage), `Makefile`,
  `CHANGELOG.md`, `CONTRIBUTING.md`, `MAINTAINING.md`, upstream CI.

- Task 0201, dead code dropped: OpenDyslexic (four Navigator fonts, the Streamer copy, its
  registration in `EPUBNavigatorViewModel`, `FontFamily.openDyslexic`), `Streamer/Toolkit/DataCompression.swift`,
  `AccessibilityMetadataDisplayGuide` with its generated strings and the `W3CAccessibilityMetadataDisplayGuide.strings`
  files (Shared and Streamer no longer have a resource bundle), `CancellableObject`, `MediatorCancellable`,
  `_Strong`. `Cancellable` (protocol) and `throttle` stay: `DefaultHTTPClient` and `NowPlayingInfo` use them.
  Notices for OpenDyslexic, DataCompression and Thorium Locales removed. `AccessibleDfA` and
  `iAWriterDuospace` are loaded by `ReadiumCSS-before.css` and stay.
