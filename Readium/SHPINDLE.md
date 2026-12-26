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
  assets (the OPDS parser and, in 0181, its model types were dropped; the HTTP client/resources in 0200,
  only `HTTPError`/`HTTPProblemDetails` stay for `ReadError`).
- `Sources/Streamer`: `PublicationOpener.swift`, `Parser/EPUB` (OPF/NCX/nav parsing),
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
  - `Decorator`, `Input`, `Preferences`, `Viewport`: highlight decorations, gestures, shared
    settings. (The PDF, TTS, audiobook and CBZ navigators were dropped in 0181: PDFs open in the
    app's own PDFKit reader and read-aloud is the app's own.)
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
- Task 0179, frame-ready snapshot: `Sources/Navigator/Toolkit/FrameReadyWait.swift`
  (`FrameReadyWait`, `CancellableCallback`) and `EPUBSpreadView.nextFrame()`/`canSignalFrame`.
  After a non-animated slide `PaginationView.waitForPaint(of:)` keeps the snapshot until the
  target page reports a drawn frame (at most 0.15 s) instead of upstream's flat 0.1 s; a page
  still loading keeps the 0.1 s.
- Task 0192, cancel-aware waiters: `Sources/Navigator/Toolkit/CancellableWaiters.swift`
  (`CancellableWaiters`, `WaiterShield`, SPI). A `go(to:)` or `waitUntilShown()` caller leaves
  when its task is cancelled; the preload loops wait shielded from cancellation.
- Task 0195: `EPUBWebViewPool.takenCount` (the open trace's pool hits); the app drains the pool
  for PDFs and in the background.
- Task 0181, cleanup audit:
  - `EPUBNavigatorViewController.updateCurrentLocation` keeps only the newest location
    computation: since 0173 each one awaits the page script, and an update read in the chapter
    just left could finish last and become the current (saved) location. DEBUG-only SPI hooks
    `willReadContentAnchor` / `didComputeLocation` for `ReadiumLocationOrderTests`.
  - `EPUBReflowableSpreadView` registers the `anchorChecked` handler in DEBUG builds only, so
    release builds skip the page script's anchor checks (they feed a DEBUG invariant).
- Task 0198, relayout location (iOS 16+ API; the package targets 15):
  - `EPUBNavigatorViewController.waitUntilCurrentSpreadShown(timeout:)`: idle *and* the spread on
    screen shown. After `_reloadSpreads()` (a rotation toggling `.auto` spreads) or a jump to an
    unloaded spread, the state is idle again before the new spread loads.
  - `refreshCurrentLocation(timeout:)`: after that wait, reads the page's progression live
    (`EPUBReflowableSpreadView.readProgressionFromPage()`, the `onScroll` formula; the posted
    `progressionChanged` arrives an animation frame after a scroll, so right after the anchor was
    put back it was the page left) and computes through the same newest-wins step as
    `updateCurrentLocation` (`computeAndNotifyLocation`), again a frame later when superseded or
    when the page was just put back on its anchor. Returns `currentLocation` without computing if
    the spread is never shown.
  - `computeAndNotifyLocation` keeps and notifies nothing for a cancelled task (only the refresh
    can be one) and schedules a regular update instead.
  - The app's relayout restore waits for the spread, puts the anchor back, and ends on the refresh.
- Task 0206, page-turn latency:
  - `Scripts/src/gestures.js` `onClick`: the `tap` message no longer carries
    `targetElement: event.target.outerHTML` (and `ClickEvent` drops the field, which nothing read).
    A margin tap hits `<body>`, so every page-turn tap serialized and posted the whole chapter;
    the web process was busy with it when the turn's `scrollBy` arrived (tap navigation ~21 ms
    vs ~0.3 ms for a swipe). Bundles rebuilt with `scripts/readium-js-build.sh`.
  - `EPUBNavigatorViewController.waitForNextFrame(timeout:)` (public, with `NextFrameOutcome`):
    the spread on screen's two-animation-frame signal from task 0179, so the app's in-chapter
    turn reveals the new page when it is drawn instead of after a flat 34 ms.
  - `EPUBNavigatorViewController.state`: a move asked for without animation (`go(to: direction)`
    with `animated: false`, every app page turn) no longer switches `isUserInteractionEnabled` off
    on the pagination view. With the web view first responder (WebKit takes it on each single
    tap), UIKit resigned and re-promoted it inside every turn, rebuilding the keyboard input views
    on the main thread (Time Profiler: the largest main-thread cost of a tap turn). Animated moves,
    jumps and loads still switch it off. This retires the app's 0057 swipe-only workaround
    (`PageTurnResponder.swift`).

- Task 0212, rotation without the app's cover (spread reload handoff):
  - `PaginationView.reloadAtIndex` no longer removes the page on screen at once: a shown current
    page stays up as the *outgoing* page (over the scroll view, no touches, hidden from VoiceOver,
    JS messages off via `OutgoingPageView.willStayAsOutgoingPage()`) at the size it was laid out at,
    centred and scaled down to fit, until the reloaded current page is shown or fails (the load
    loop's `markReadyWhenShown`, with the loop's own generation), the reader moves elsewhere
    (`setCurrentIndex`), the pagination is removed, or `reloadHandoffTimeout` (5 s). A second
    reload before the first is shown keeps the original outgoing page and drops the unshown one.
  - `EPUBNavigatorViewController.viewWillTransition`: when the new size turns two-page spreads on
    or off (`EPUBNavigatorViewModel.viewSizeWillChange` now returns that), it calls
    `PaginationView.holdCurrentPageForReload()` before UIKit applies the size, so the reader's page
    is not relaid out for a layout that the reload throws away (its content inset is held too,
    `EPUBSpreadView.isLayoutHeld`). Released by the reload, or after `reloadHandoffTimeout`.
  - `go(to direction:)` first waits for the reloaded current spread
    (`PaginationView.waitForCurrentPageLoad()`, bounded by `onDemandLoadTimeout`): from a spread
    still loading it found no page and moved to the next resource. A failed or timed-out spread
    still lets the turn through; a reload in between drops it. The waiter rechecks readiness
    where it registers (a page settling just before resumes no one).
  - `computeAndNotifyLocation` reads and notifies nothing (`.keptLastLocation`) until the current
    spread has placed the location it was loaded for (`EPUBSpreadView.hasPlacedLocation`;
    reflowable: once its first move after loading is done). After a reload the navigator is idle
    before that, and a location read then was nil or page 1; a second reload (rotating back)
    started from it and showed page 1.
  - `EPUBReflowableSpreadView.spreadDidLoad`: a progression-only load moves to its progression
    again after the settle, before its text is held (a relayout during the settle could leave it
    clamped at page 1), unless a newer move started meanwhile (`moveCount`): the newer one wins.

- Task 0217, a jump holds the page it landed on: `EPUBReflowableSpreadView.scroll(toProgression:)`,
  `scroll(toTagID:)` and `scroll(toLocator:)`, when instant and paginated, stick the landed page's
  content anchor in the same script that unsticks and scrolls (`stickAfterJump`). Before, the anchor
  stayed unstuck until the next reported location stuck one; a relayout in that gap (the app's line
  fit inset right after the restore's own move) dropped the page to the chapter's first one, which
  was then stuck, reported and saved (the ReaderRender gate's "opened at chapter1 page 1/18").
  Animated jumps, page turns and scroll mode still stick on the next location.

- Task 0239, selection-drag paging (paginated reflowable spreads only):
  - WebKit's text-selection autoscroll (UIKit asks `WKContentView` `startAutoscroll:` /
    `autoscrollToPoint:`; the web process then scrolls the main frame every 50 ms) slid a paginated
    chapter a few points at a time as soon as a selection came near the text edge.
    `SelectionAutoscrollGate` replaces those two private methods once (Objective-C runtime) and asks
    a per-web-view policy (associated object on the content view); a view without one autoscrolls
    as before. `EPUBReflowableSpreadView.setupWebView` refuses autoscroll unless in scroll mode. If
    a later iOS renames the methods the gate replaces nothing and the clamp below still holds the page.
  - `SelectionDragPager` (one per reflowable spread; a passive recognizer on the window, touches
    on the spread's own views only): while a finger is down with a selection and the scroll view is
    not being swiped, the page is held on its boundary (`scrollViewDidScroll` puts back any other
    scroll) and `SelectionDragPaging` (pure, unit tested) turns one whole page (the tap turn's
    instant `scrollBy`) after a 0.5 s dwell in the outer 16 pt of either edge, again every 0.7 s
    while the finger stays, and nothing once it leaves the zone. No turn past the chapter's first
    or last page. Ends on lift, swipe, selection gone, a page-width change, or a reader move
    (`go(to:)`, which suspends it until the finger lifts). `EPUBSpreadView.selectionStateDidChange`
    is the subclass hook for selection messages (an outgoing page reports none).

- Task 0252, an anchor only from the reported page: after a burst of turns the web view's scroll can
  jump back to an older page for a moment, between a location's progression and its content anchor.
  `__vrAnchor.current(progression)` returns the page it read and the progression's page, and holds a
  new anchor only when they are the same. `computeCurrentLocationAndViewport` drops a mismatched one,
  tells the delegate (`didDiscardContentAnchorOnPage`) and reads again after 16 and 32 ms; then the
  location goes without an anchor. An anchor already held was checked when it was taken and is on
  screen, so there the progression is the stale one and is read again from the page. A navigator that
  is no longer idle after a retry keeps the last location and schedules a regular update.

- Task 0253, a page WebKit reverts comes back: the UI and web processes each keep the scroll offset,
  and one from earlier in a burst of turns (or from the old layout after a rotation or font change)
  can arrive about 0.1 s later and replace the new one. The page then showed an older page, and often
  nothing was reported because the progression was what it had been.
  - `readium-anchor.js` keeps the page an instant turn, a jump or a relayout landed on for 1 s. A
    scroll away from it that nobody asked for is undone inside the scroll event, at most twice.
    `unstick()` (every turn, jump and drag) forgets it; a live selection, another layout and scroll
    mode are left alone. The held content anchor outranks it: when `place()` moves the page, that is
    the landed page from then on (else the two fight, e.g. over images arriving in a chapter's start).
    After the second repair both are let go, so the anchor does not restart the fight.
  - Instant turns are made by `__vrAnchor.turn(dx)`, which counts from the landed page when an older
    one is up and decides the chapter's edge (false: go to the next resource). Animated turns
    (read aloud) and pages without the script keep upstream's `scrollBy`, unguarded.
  - Each repair, and each time a held anchor's page is put back in an unchanged layout, reaches the
    delegate as `didRepairRevert` (`PageRevertRepair`).

## Third-party packages (still pinned SPM remotes)
CryptoSwift, Zip, DifferenceKit, ReadiumFuzi, ReadiumZIPFoundation, SwiftSoup (Navigator only). Versions are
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
- Task 0200 (the app hands only EPUBs to Readium over file URLs; PDFs open in PDFKit):
  - Open path: `DefaultPublicationParser` is `EPUBParser` alone (init has no arguments);
    `AssetRetriever(httpClient:)` and `DefaultResourceFactory` are gone (the app builds
    `AssetRetriever(formatSniffer:resourceFactory: FileResourceFactory(), archiveOpener:)`, and
    `FileResourceFactory` got a public init); the deprecated `httpServer:` init of
    `EPUBNavigatorViewController` is gone. `PDFFormatSniffer` stays so a PDF is sniffed and fails
    to open with a clean "format not supported" error.
  - Streamer: `Parser/PDF` (incl. LCPDF services), `Parser/Audio`, `Parser/Image`, `Parser/Readium`
    (WebPub, guided-navigation service), `Parser/EPUB/SMIL`. `SMILParser.parseClockValue` moved to
    `Parser/EPUB/SMILClockValue.swift` (used by OPF `media:duration`); `EPUBParser` no longer
    registers content, guided-navigation or search services.
  - Shared: `Toolkit/PDF`; `Toolkit/HTTP` except `HTTPError`/`HTTPProblemDetails`
    (`HTTPError.errorResponse` now carries `status: Int`, `problemDetails()` and `HTTPResult` removed
    with `HTTPResponse`); `Publication/GuidedNavigation`, `Services/GuidedNavigation`,
    `Services/Search`, `Services/Cover`, the Content service (`ContentService`, `ContentTokenizer`,
    `Iterators`; `Content.swift` stays for the image viewer), `ResourceContentExtractor`,
    `Toolkit/Tokenizer`, `Extensions/UIImage`; sniffers for OPDS, RWPM, LCPL, RAR, RPF, ZAB (audiobook)
    and Comic, removed from `DefaultFormatSniffer`. `PublicationServicesBuilder` lost the content,
    cover, guidedNavigation and search factories.
  - `ReadiumShared` no longer depends on SwiftSoup (only `ReadiumNavigator` imports it, so the
    package and its notice stay).
- Task 0181 (nothing referenced them): `Navigator/PDF`, `Navigator/TTS`, `Navigator/Audiobook`,
  `Navigator/CBZ`, `DirectionalNavigationAdapter`, `DragPointerObserver`,
  `InputObservingGestureRecognizerAdapter`, `Toolkit/CursorList`, `Toolkit/TargetAction`,
  `Toolkit/Extensions/Range`; `Shared/Toolkit/Media` (audio session, Now Playing),
  `Shared/OPDS` and `Publication/Extensions/OPDS` (OPDS model types), `Locator+Audio`,
  `Properties+Archive`, `Keychain`, `DocumentTypes`, `Benchmark`; `Streamer/Toolkit/StringExtension`;
  the unimported hypothesis files (`anchoring/html.js`, `pdf.js`, `placeholder.js`, `test/`) and
  ReadiumCSS's `ebpaj_fonts_patch.css` and `ReadMe.md`. The OPDS format sniffer and
  `MediaType.isOPDS` stay (format detection).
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
