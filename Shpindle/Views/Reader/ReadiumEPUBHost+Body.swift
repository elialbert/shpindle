// Purpose: Feature #42 — body + open/teardown lifecycle for `ReadiumEPUBHost`,
// extracted from `ReadiumEPUBHost.swift` so the host stays under the ~300-line
// budget as it accreted WIs 5–12 + the WI-7/8/10b refinements. The `@State` and
// the `body` requirement stay on the struct (SwiftUI); this file owns the
// composed `coreBody`, the `.ready` navigator builder, and the `.task`/
// `.onDisappear` lifecycle helpers.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReadiumNavigatorRepresentable.swift,
//   ReadiumEPUBHost+Background.swift (backgroundComposited),
//   ReadiumEPUBHost+Highlights.swift (highlightObservers, handleReadiumSelection),
//   ReadiumEPUBHost+TTSFollow.swift (ttsFollowObservers)

#if canImport(UIKit)
import SwiftUI
import UIKit
import ReadiumShared

extension ReadiumEPUBHost {

    @ViewBuilder
    var coreBody: some View {
        Group {
            switch viewModel?.state {
            case .ready(let publication):
                // WI-10b: wrap the navigator chain with the TTS-follow observers
                // (in `+TTSFollow`). The wrapped navigator auto-advances to track
                // the spoken position.
                ttsFollowObservers(readyNavigator(publication: publication),
                                   spineHrefs: publication.readingOrder.map(\.href))
            case .failed:
                // Reuse the existing reader's failure messaging (rule 51 — no
                // new chrome): the same copy the dispatcher shows when a book
                // cannot be opened.
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("Unable to open this book.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("readiumOpenErrorView")
            case .loading, .none:
                ProgressView()
            }
        }
        .task { await openHostTask() }
        // WI-8: highlight observers (selection-popover present + create,
        // decoration clear, import re-restore) are attached in `body`, OUTSIDE
        // the ZStack that layers the bottom chrome (task 0010 — see there).
        // Bug #303: select → Note parity — observe `.readerAnnotationRequested`
        // and present the designed `AddNoteSheet` (rule 51 reuse). Lives in the
        // `+Annotations` extension's `annotationObservers` modifier.
        .modifier(annotationObservers)
        // Bug #302: present the unified highlight-action popover (color / note /
        // copy / share / delete) when a stored highlight is TAPPED. The adapter's
        // `observeDecorationInteractions` posts `.readerHighlightTapped`; this
        // presenter (the same one legacy EPUB / TXT / MD attach) observes it and
        // opens the designed popover over `highlightCoordinator` (a
        // `HighlightMutating`). Inert until the coordinator is built / in previews
        // (the `IfAvailable` variant returns self when `mutating` is nil).
        .unifiedHighlightPopoverPresenterIfAvailable(
            modelContainer: modelContainer,
            bookFingerprintKey: fingerprint.canonicalKey,
            mutating: highlightCoordinator,
            theme: settingsStore.theme,
            // Bug #316: supply the navigator's view as the popover host so a
            // tapped highlight (now carrying a non-zero point-derived anchor —
            // see `ReadiumDecorationHighlightAdapter.tapEvent`) opens as the
            // designed anchored CARD. Without a host view, `resolvedForm`
            // degrades even a non-zero rect back to the bottom sheet. The
            // decoration's `point`/`rect` are already in this view's space.
            hostViewProvider: { [weak highlightAdapter] in highlightAdapter?.hostView }
        )
        .onChange(of: inkSession?.ownAnnotations) { _, _ in snapshotModel.contentChanged() }
        .onChange(of: inkSession?.teammateAnnotations) { _, _ in snapshotModel.contentChanged() }
        .onChange(of: openFailed) { _, failed in
            if failed { snapshotModel.dismiss() }
        }
        .onDisappear { onHostDisappear() }
        // Bug #345 (Codex round-1 High): pause/resume the session with the
        // scene phase so backgrounded time never counts.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active { navCommander.speedTracker.interrupt() }
            handleScenePhaseChange(newPhase)
        }
        .onChange(of: timeLeftActive, initial: true) { _, on in
            configureTimeLeft(enabled: on)
        }
        .task(id: TimeLeftSetup(ready: isPublicationReady, on: timeLeftActive)) {
            await loadTimeLeftBookLength()
        }
    }

    /// The Readium navigator view + its WI-9a nav observers for `.ready`. Extracted
    /// so `coreBody` stays compact and the WI-10b TTS-follow wrap reads as one line.
    @ViewBuilder
    func readyNavigator(publication: ReadiumShared.Publication) -> some View {
        // WI-7: read `theme` + `typography` directly here so SwiftUI tracks
        // both as `@Observable` dependencies of this body — a
        // Display-settings change mutates one of them, re-runs the body, and
        // re-builds the representable with fresh preferences, which
        // `updateUIViewController` then re-submits.
        ReadiumNavigatorRepresentable(
            publication: publication,
            preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                theme: settingsStore.theme,
                typography: settingsStore.typography,
                // Gate-4 round-1: feed the per-format-calibrated `.epub` size (the
                // same calibration band the legacy EPUB engine renders through) so
                // perceived font size stays consistent across the two engines.
                calibratedFontSizePt: settingsStore.calibrator.calibratedSize(
                    forUnified: settingsStore.typography.fontSize, target: .epub
                ),
                // WI-7: clear the HTML body background so the composited
                // ThemeBackgroundView shows through (photo/custom-bg path).
                transparentBackground: shouldRenderTransparentBackground,
                isCJKContent: ReadiumEPUBReaderViewModel.isCJKLanguage(
                    publication.metadata.languages.first
                ),
                screenBrightness: settingsStore.theme.supportsEPUBTextDimming ? screenBrightness : 1,
                textBrightnessOffset: settingsStore.epubTextBrightnessOffset
            ),
            fingerprintKey: fingerprint.canonicalKey,
            readerToken: readerToken,
            initialLocation: restoredLocator,
            // Med-2: a representable can only return a placeholder controller
            // synchronously, so a navigator-init throw routes here to flip the host
            // to `.failed`. `[weak viewModel]` avoids mutating @State during render.
            onNavigatorInitFailure: { [weak viewModel] message in
                viewModel?.markNavigatorInitFailed(message)
            },
            // WI-6: forward `locationDidChange` into the VM's debounced save.
            // `@MainActor @Sendable` so the coordinator stays decoupled from the VM.
            onLocationChange: { [weak viewModel] locator in
                // Feature #85 WI-1: cross-engine restore one-shot — BEFORE any
                // save/record. The FIRST relocate fired at the book START
                // (the cross-engine fallback opened there). Convert the staged
                // position against THIS publication's reading order
                // (container-relative; the navigator is attached now, so
                // navCommander is valid) and navigate ONCE, then RETURN —
                // skipping the transient-start save (Gate-4 round-1 High: a
                // dismiss-before-navigate must NOT persist book-start over the
                // scroll position) + record + downstream. The navigate's own
                // relocate handles persistence at the real position. A failed
                // conversion clears the pending and falls through (best-effort
                // save of start), never stranding the open. Task 0012: this is
                // also how a removed-engine position opens.
                if let pending = pendingCrossEngineRestore {
                    pendingCrossEngineRestore = nil
                    if let target = ReadiumEPUBReaderViewModel.legacyRestoreTarget(
                        for: pending,
                        spineHrefs: publication.readingOrder.map(\.href)
                    ) {
                        navCommander.navigate(to: target)
                        return
                    }
                }
                viewModel?.save(readiumLocator: locator)  // WI-6 save
                // Review of #219: a launch shows the stored picture before it can
                // read this position; the store learns when the page left it.
                if let key = snapshotKey(for: locator, size: snapshotModel.size) {
                    snapshotModel.pageShown(key)
                }
                // Remember the live locator (see `currentShpindleLocator`).
                // Compose — the WI-6 save above still runs.
                lastKnownReadiumLocator = locator
                navCommander.historyPersister?.noteLocation(locator)
                inkLayer.updateLocator(
                    href: locator.href.string, progression: locator.locations.progression,
                    position: locator.locations.position)
                inkSession?.notifyPageChanged()
                // Task 0182: the bookmark icon follows the page on screen.
                bookmarks?.pageDidChange()
                // Feature #85 WI-1: record the freshest engine-neutral position
                // for the next host to read on a mode toggle / reopen.
                // Task 0247: not while visiting from an Updates note (not where the reader is reading).
                if viewModel?.isVisiting != true, let neutral = ReadiumEPUBReaderViewModel.makeShpindleLocator(
                    from: locator, fingerprintKey: fingerprint.canonicalKey,
                    fingerprint: fingerprint, originalFormat: fingerprint.format
                )?.legacyLocator {
                    ReaderPositionHandoff.shared.record(neutral, forKey: fingerprint.canonicalKey)
                }
                // Bug #299: update the bottom-chrome scrubber + labels off the
                // same relocate.
                updateBottomChrome(from: locator)
                // Bug #313: the Readium host was the only format host that never
                // posted `.readerPositionDidChange`, so `currentLocator` stayed
                // nil → the TOC couldn't focus the current chapter. Post the
                // relocate's Shpindle locator — but only when its href resolves to
                // a known spine href (Codex Gate-4 MED), so an unresolved href
                // never overwrites a good `currentLocator` with a non-TOC-matchable
                // position.
                ReadiumPositionBroadcast.post(
                    ReadiumPositionBroadcast.spineResolved(
                        currentShpindleLocator(from: locator),
                        spineHrefs: epubSpineHrefs,
                        // Bug #318: the Readium reading-order hrefs, parallel to the
                        // parser's `epubSpineHrefs`, let a duplicate-basename
                        // relocate (whose href the normalizer left raw) map by index
                        // to its OPF spine href instead of being skipped.
                        readingOrderHrefs: publication.readingOrder.map(\.href)
                    ),
                    readerToken: readerToken,
                    visible: navCommander.visibleProgressions?()?[locator.href.string]
                )
            },
            onRenderedPaginationChange: { href, metrics in
                inkLayer.recordRenderedMetrics(metrics, forHref: href)
            },
            // WI-8 (new-highlight): cache the finalized selection + surface the
            // designed color-picker popover (handler in `+Highlights`).
            onSelection: { handleReadiumSelection($0, rect: $1) },
            // WI-8: the host-owned highlight adapter — bound to the live navigator
            // in the representable, detached on teardown.
            highlightAdapter: highlightAdapter,
            navCommander: navCommander,
            // WI-7: make the navigator view + spine WebViews transparent so the
            // ThemeBackgroundView composited behind shows through.
            transparentBackground: shouldRenderTransparentBackground,
            // Bug #340: themed selection wash + accent handles (parity with the
            // legacy engine's ::selection rule and #324's UITextView tint).
            // Task 0168: dimmed with the screen in low light.
            selectionAccentCSS: settingsStore.theme.selectionCSSColors(screenBrightness: screenBrightness).accent,
            selectionTextCSS: settingsStore.theme.selectionCSSColors(screenBrightness: screenBrightness).text,
            selectionTintColor: settingsStore.theme.selectionAccentColor(screenBrightness: screenBrightness),
            // Task 0152: link colours + image opacity follow the body text.
            lowLightStyle: settingsStore.theme.epubLowLightStyle(
                screenBrightness: screenBrightness, offset: settingsStore.epubTextBrightnessOffset),
            isChromeVisible: isChromeVisible,
            isDrawModeActive: isDrawModeActive,
            settingsStore: settingsStore,
            inkLayer: inkLayer,
            snapshotModel: snapshotModel
        )
        // WI-9a: the jump observer resolves a (legacy, OPF-relative) Shpindle
        // `Locator` href against the publication's reading-order.
        .onReceive(NotificationCenter.default.publisher(for: .readerRefreshVisibleRange)) { _ in
            broadcastVisibleRange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerNextPage)) { _ in
            guard InkDrawModeGestureGate.allowsPageTurnTap(isDrawModeActive: isDrawModeActive) else { return }
            navCommander.nextPage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerPreviousPage)) { _ in
            guard InkDrawModeGestureGate.allowsPageTurnTap(isDrawModeActive: isDrawModeActive) else { return }
            navCommander.previousPage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerVisitDidChange)) { notification in
            guard notification.object as? String == fingerprint.canonicalKey else { return }
            visitChanged(notification.readerVisitEvent)
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerNavigateToLocator)) { notification in
            // Task 0159: every source but read aloud and restore records Back.
            let source = ReaderNavigationIntent.source(from: notification.userInfo)
            let operation = notification.userInfo?[ReaderNavigationIntent.performanceKey] as? ReaderPerformance.Operation
                ?? source.performanceOperation
            let trace = ReaderPerformance(operation)
            guard let vLocator = notification.object as? Locator,
                  var readiumLocator = ReadiumEPUBReaderViewModel.readiumLocator(
                    fromShpindle: vLocator,
                    spineHrefs: publication.readingOrder.map(\.href)
                  ) else {
                trace.finish(completed: false)
                return
            }
            // Task 0173: a synced position keeps its place in the text.
            if let data = notification.userInfo?[ReaderNavigationIntent.locatorDataKey] as? Data {
                readiumLocator = ReadiumEPUBReaderViewModel.attachingContentAnchor(
                    from: data, to: readiumLocator, readingOrder: publication.readingOrder.map(\.href))
            }
            trace.mark("mapped")
            // Task 0182: a bookmark goes by its saved text, which a reflow may
            // have moved off the saved progression's page.
            if source == .bookmark, let quote = vLocator.textQuote, !quote.isEmpty,
               let jump = navCommander.navigateToBookmark {
                let target = ReadiumShared.Locator(
                    href: readiumLocator.href, mediaType: readiumLocator.mediaType,
                    locations: readiumLocator.locations)
                jump(target, .init(quote: quote, before: vLocator.textContextBefore,
                                   progression: vLocator.progression), trace)
                return
            }
            if let navigate = navCommander.tracedNavigate {
                navigate(readiumLocator, source, trace)
            } else {
                trace.finish(completed: false)
            }
        }
    }

    /// Host open lifecycle (`.task`): VM + highlight coordinator, restore saved
    /// position before mount, open parser + publication, restore.
    func openHostTask() async {
        guard viewModel == nil else { return }
        // Task 0159: taken before the first await, so a close at any point of
        // the open invalidates it (and this open never installs history).
        navCommander.historySession += 1
        let historySession = navCommander.historySession
        ReaderOpenTrace.mark("hostTask")
        let persistence = PersistenceActor(modelContainer: modelContainer)
        let vm = ReadiumEPUBReaderViewModel(
            fileURL: fileURL,
            fingerprint: fingerprint,
            persistence: persistence,
            deviceId: ReaderContainerView.deviceId
        )
        viewModel = vm
        // Task 0247: opened for an Updates note: a visit until it becomes reading.
        vm.isVisiting = ReaderVisit.shared.isVisiting(fingerprint.canonicalKey)
        // Task 0145: only a host with a view model can flush on background, so only
        // then does the app-level flush stand down.
        shpindexSync?.registerBackgroundFlusher(flusherId, owner: vm)
        // WI-8: build the highlight coordinator over the host-owned adapter so
        // restore-on-open + the `.readerHighlightRemoved` observer route through
        // the shared highlight lifecycle (mirrors the legacy EPUB container). The
        // adapter binds to the navigator separately (in the representable) once
        // `state == .ready`.
        let coordinator = HighlightCoordinator(
            renderer: highlightAdapter,
            persistence: persistence,
            bookFingerprintKey: fingerprint.canonicalKey
        )
        highlightCoordinator = coordinator
        // WI-6: load the saved position BEFORE the navigator mounts (the
        // representable is only built once `state == .ready`) so the navigator
        // opens directly at the restored locator instead of the start. nil →
        // open at the start (first-open / nothing saved).
        // Feature #85 WI-1: same-engine restore (the `.readium` envelope) opens
        // directly at the position via `initialLocation`. If the envelope is
        // absent (a row written by the removed WKWebView engine, or a restored
        // payload with only a `Locator`), stage a CROSS-ENGINE restore — the freshest
        // in-session handoff position, else the disk legacy locator — applied
        // ONCE post-open in the navigator's first `onLocationChange`, because
        // converting its href needs the publication's reading order (only
        // available after `vm.open()`). Avoids the scroll→paged book-top restart
        // (Gate-2 Critical) without the pre-mount race (Gate-4 round-1 High).
        highlightAdapter.onDecorationsChanged = { [snapshotModel] in snapshotModel.contentChanged() }
        // Task 0159: the position and its provenance come from one read.
        let saved = (try? await persistence.savedPositionSnapshot(bookFingerprintKey: fingerprint.canonicalKey))
            ?? PersistenceActor.SavedPositionSnapshot()
        if let envelope = saved.envelope.flatMap(ReadiumEPUBReaderViewModel.readiumLocator(from:)) {
            restoredLocator = envelope
            // Task 0181: the restore's own report of it is not a new place.
            vm.noteRestoredPlace(envelope)
            if vm.isVisiting {
                ReaderVisit.shared.noteSavedPlace(Self.visitSpot(envelope), forBook: fingerprint.canonicalKey)
            }
            snapshotModel.leaving = { [self] in captureOpenSnapshot() }
            snapshotModel.prepare { [self] size in
                snapshotKey(for: envelope, size: size)
            }
        } else if let handoff = ReaderPositionHandoff.shared
            .latestLocator(forKey: fingerprint.canonicalKey) {
            pendingCrossEngineRestore = handoff
            snapshotModel.noSavedPosition()
        } else {
            pendingCrossEngineRestore = try? await persistence.loadPosition(
                bookFingerprintKey: fingerprint.canonicalKey)
            snapshotModel.noSavedPosition()
        }
        // Build the parser BEFORE `vm.open()` mounts the navigator so spine hrefs
        // are available to the first relocate.
        ReaderOpenTrace.mark("position")
        // Saved highlights and ink load from the store while the book parses,
        // so the first page shows them without delaying the navigator.
        // The ink load has its own lifetime: SwiftUI can cancel this task while
        // the reader stays on screen (task 0026).
        let inkLoad = Task { await loadInkAnnotationsForOpen() }
        // Task 0159: read off the main thread while the book parses.
        let historyKey = fingerprint.canonicalKey
        let historyLoad = Task.detached(priority: .userInitiated) {
            await ReaderJumpHistoryStore.shared.load(key: historyKey)
        }
        async let highlights: Void = coordinator.restoreAll()
        await openParser()
        ReaderOpenTrace.mark("parser")
        // Submit the full saved set on the navigator's first spread load.
        await highlights
        ReaderOpenTrace.mark("highlights")
        installJumpHistory(
            await historyLoad.value, openingAt: restoredLocator,
            openedFromSync: restoredLocator != nil && saved.cameFromSync, session: historySession)
        await vm.open { publication in
            await inkLoad.value
            prepareInkLayer(for: publication)
            ReaderOpenTrace.mark("inkLoaded")
        }
        // Codex round-2 Medium: if the open completed while the app was
        // already backgrounded (user opened a book and immediately switched
        // away), pause the just-begun session so background time never
        // counts; the `.active` transition resumes it.
        if scenePhase != .active {
            await vm.onBackground()
        }
        if case .ready(let publication) = vm.state {
            await loadInkPositions(for: publication)
        }
    }

    /// Host teardown (`.onDisappear`). High (bug #252 lesson): the host owns the
    /// VM (+ its `Publication`) via @State, so close fires only on a genuine nav
    /// pop — releasing file handles deterministically. Registry + navigator
    /// teardown live in `dismantleUIViewController`. `closeAndFlush()` awaits the
    /// final position save in a background task so it survives the dismiss.
    /// Bug #345 (Codex round-1 High): pause/resume the reading session with
    /// the scene phase so backgrounded time never counts (mirrors the legacy
    /// EPUB container's handler, incl. the background-task guard around the
    /// final flush).
    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        guard let viewModel else { return }
        switch newPhase {
        case .background, .inactive:
            captureOpenSnapshot()
            flushJumpHistory()
            let sync = shpindexSync
            let backgroundTask = BackgroundTaskGuard(name: "reader background save")
            Task {
                let trace = ReaderPerformance(.backgroundSave)
                await viewModel.onBackground()
                trace.finish()
                // Task 0159: the history writes queued above land before suspension.
                await ReaderJumpHistoryStore.shared.flushed()
                // Task 92 (booksync §16.5): push the just-saved position before
                // iOS suspends the app, instead of waiting out the debounce.
                if newPhase == .background {
                    await sync?.flushPendingPush(reason: ShpindexSyncCoordinator.appBackgroundReason, force: true)?.value
                }
                #if DEBUG
                // Task 0127: the render tests kill the app only after this.
                ReaderOpenTrace.mark("backgroundSaved")
                #endif
                backgroundTask.end()
            }
        case .active:
            navCommander.onForeground?()
        @unknown default:
            break
        }
    }

    /// Task 0247: a visit started in the open book (a link while it is on screen) stops its
    /// saves; a visit that became reading saves the place on screen. The end of a visit
    /// (back, close) changes nothing here: the reader is going away and must not save.
    func visitChanged(_ event: ReaderVisit.Event?) {
        guard let viewModel else { return }
        switch event {
        case .start:
            viewModel.isVisiting = true
            navCommander.historyPersister?.isPaused = true
            ReaderVisit.shared.noteSavedPlace(Self.visitSpot(viewModel.savedPlace), forBook: fingerprint.canonicalKey)
        case .promoted:
            viewModel.visitBecameReading()
            if let place = lastKnownReadiumLocator {
                viewModel.save(readiumLocator: place)
                if let neutral = ReadiumEPUBReaderViewModel.makeShpindleLocator(
                    from: place, fingerprintKey: fingerprint.canonicalKey,
                    fingerprint: fingerprint, originalFormat: fingerprint.format)?.legacyLocator {
                    ReaderPositionHandoff.shared.record(neutral, forKey: fingerprint.canonicalKey)
                }
                navCommander.historyPersister?.noteLocation(place)
            }
            navCommander.historyPersister?.isPaused = false
            navCommander.historyPersister?.flush()
        case .back, .close, nil:
            break
        }
    }

    /// A Readium place as a PositionTrace spot (task 0247's visit lines).
    static func visitSpot(_ locator: ReadiumShared.Locator?) -> PositionTrace.Spot? {
        guard let locator else { return nil }
        return PositionTrace.Spot(
            href: locator.href.string, progression: locator.locations.progression,
            totalProgression: locator.locations.totalProgression, position: locator.locations.position)
    }

    func onHostDisappear() {
        shpindexSync?.unregisterBackgroundFlusher(flusherId)
        snapshotModel.dismiss()
        snapshotModel.detach()
        ReaderOpenTrace.end(completed: false)
        // Task 0159: saved (with the place) before the in-memory stacks go.
        flushJumpHistory()
        // An open still in progress must not install (and save) its snapshot.
        navCommander.historySession += 1
        navCommander.linkHistory.onChange = nil
        navCommander.historyPersister = nil
        navCommander.linkHistory.reset()
        progressSeekTask?.cancel()
        progressSeekTask = nil
        progressSeek.state = ReaderProgressSeekState()
        // Bug #352: drop any pending restore re-assert on teardown — disarm
        // AND cancel the delayed navigate so it can't fire against a
        // re-mounted host (Codex round-1/3 Medium).
        guard let viewModel else { return }
        let sync = shpindexSync
        let backgroundTask = BackgroundTaskGuard(name: "reader close save")
        Task {
            await viewModel.closeAndFlush()
            // Task 92 (booksync §16.5): leaving the book pushes its position now.
            await sync?.flushPendingPush(reason: "book closed", force: true)?.value
            await ReaderJumpHistoryStore.shared.flushed()
            backgroundTask.end()
        }
    }
}
#endif

extension ReadiumEPUBHost {
    /// Task 0223: the chapter fraction on screen right now, announced for the Annotations sheet.
    @MainActor
    func broadcastVisibleRange() {
        let href = navCommander.currentLocation?()?.href.string
        let range = href.flatMap { navCommander.visibleProgressions?()?[$0] }
        ReadiumPositionBroadcast.postVisibleRange(range, readerToken: readerToken)
    }
}
