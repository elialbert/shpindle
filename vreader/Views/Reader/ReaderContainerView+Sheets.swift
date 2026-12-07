// Purpose: Sheets, deferred setup, and chrome overlay for ReaderContainerView.
// Also hosts the Feature #60 WI-6c More-menu popover composition
// (`readerMorePopoverOverlay`) and its row-action router
// (`handleMoreMenuAction`).
//
// @coordinates-with: ReaderContainerView.swift, ReaderTopChrome.swift,
//   ReaderMorePopover.swift, ShareSheet.swift, SearchView.swift,
//   ReaderSearchCoordinator.swift, BookContentCache.swift

import SwiftUI

extension ReaderContainerView {

    // MARK: - TTS Integration (WI-B03)

    /// Starts or stops TTS read-aloud. If currently speaking, stops.
    /// Otherwise sources the book text and starts speaking.
    ///
    /// `@MainActor` (feature #57): explicit so the AZW3/MOBI branch's
    /// WKWebView touch (`extractPlainText()`, itself `@MainActor`) has
    /// a stated, checkable isolation contract rather than relying on
    /// SwiftUI `View` inference. Both call sites — the More-menu
    /// "Read aloud" row and the DEBUG `.debugBridgeTTSCommand`
    /// observer — are already main-actor contexts.
    @MainActor
    func startTTS() {
        if ttsService.state != .idle {
            ttsService.stop()
            return
        }

        // Use already-loaded text content if available (any format).
        if let text = ttsLoadedText, !text.isEmpty {
            speakLoadedText()
            return
        }

        switch TTSTextSource.source(for: resolvedBookFormat) {
        case .foliateExtraction:
            // Feature #57: AZW3/MOBI text comes from the Foliate
            // WKWebView, not from the file.
            startAZW3TTS()
        case .fileLoad:
            Task {
                let format = book.format.lowercased()
                var text = await contentCache.getText(for: resolvedFileURL, format: format)
                if text == nil {
                    text = await ReaderTTSTextLoader.loadText(fileURL: resolvedFileURL, format: format)
                }
                if let text, !text.isEmpty {
                    ttsLoadedText = text
                    speakLoadedText()
                }
            }
        }
    }

    /// Feature #57: speak `ttsLoadedText` from the current position.
    /// Every text-ready path (cached, file-load, AZW3 extraction) starts
    /// speech through this one helper.
    @MainActor
    private func speakLoadedText() {
        guard let text = ttsLoadedText, !text.isEmpty else { return }
        let offset = currentLocator?.charOffsetUTF16 ?? 0
        withAnimation(.easeInOut(duration: 0.2)) {
            ttsService.startSpeaking(text: text, fromOffset: offset)
        }
    }

    /// Feature #57 (round-2 Finding 1): AZW3/MOBI TTS start with an
    /// explicit in-flight extraction gate, so a rapid second speaker tap
    /// does not spawn a duplicate whole-book walk or duplicate speech.
    /// The host holds the extraction `Task` in `@State azw3ExtractionTask`.
    @MainActor
    private func startAZW3TTS() {
        let inFlight = azw3ExtractionTask != nil
        guard TTSTextSource.shouldStartExtraction(
            extractionInFlight: inFlight,
            cachedText: ttsLoadedText
        ) else { return }

        // `extractPlainText()` carries its own 12 s timeout, so this Task
        // always completes and the gate always clears.
        let task = Task { @MainActor () -> String? in
            await foliateCoordinatorBox.coordinator?.extractPlainText()
        }
        azw3ExtractionTask = task

        Task { @MainActor in
            let text = await task.value
            // Reader dismissed while the walk ran → `.onDisappear`
            // cancelled `task`; suppress late speech.
            guard !task.isCancelled else { return }
            azw3ExtractionTask = nil
            guard ttsService.state == .idle else { return }
            guard ttsLoadedText == nil else { return }
            guard let text, !text.isEmpty else { return }
            ttsLoadedText = text
            speakLoadedText()
        }
    }

    // MARK: - Deferred Setup (bug #64)

    /// Triggers full search setup (indexing) when search sheet opens.
    /// prepareService() may have already created the service; setup() handles that.
    func ensureSearchReady() {
        guard let fingerprint = DocumentFingerprint(canonicalKey: book.fingerprintKey) else { return }
        Task {
            await searchCoordinator.setup(
                fingerprint: fingerprint,
                fileURL: resolvedFileURL,
                format: book.format.lowercased()
            )
        }
    }

    /// Lazily builds TOC entries. Idempotent — early-returns when
    /// entries are already present. Feature #62: flips `tocDidLoad` once
    /// the build resolves so `TOCSheet` can tell "this book ships no
    /// TOC" apart from "the TOC is still loading".
    func ensureTOCReady() {
        guard tocEntries.isEmpty else {
            // TOC already built (e.g. by an earlier call) — the load is
            // logically complete; mark it so `TOCSheet` won't withhold
            // a genuine empty state.
            tocDidLoad = true
            return
        }
        guard let fingerprint = DocumentFingerprint(canonicalKey: book.fingerprintKey) else { return }
        Task {
            let built = await ReaderTOCFactory.buildTOCDetailed(
                format: book.format.lowercased(),
                fileURL: resolvedFileURL,
                fingerprint: fingerprint
            )
            tocEntries = built.entries
            // Bug #313 r2: the spine order rides along so the TOC sheet can
            // resolve entry-less spine items to the preceding entry.
            tocSpineHrefs = built.spineHrefs
            tocDidLoad = true
        }
    }

    var epubProgressChapterTitle: String? {
        guard let currentLocator,
              let index = TOCChapterProgress.epubChapterIndex(
                  at: currentLocator, entries: tocEntries, spineHrefs: tocSpineHrefs
              ) else { return nil }
        return tocEntries[index].title
    }

    // MARK: - Sheets & Placeholders

    /// Search sheet — uses SearchView when search pipeline is ready.
    @ViewBuilder
    var searchSheet: some View {
        if let searchViewModel = searchCoordinator.searchViewModel {
            SearchView(
                viewModel: searchViewModel,
                theme: settingsStore.theme,
                onNavigate: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator,
                        object: locator
                    )
                    showSearch = false
                },
                onDismiss: {
                    showSearch = false
                },
                bookTitle: book.title
            )
            .accessibilityIdentifier("searchSheet")
        } else {
            NavigationStack {
                ProgressView("Preparing search\u{2026}")
                    .navigationTitle("Search")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Done") {
                                showSearch = false
                            }
                        }
                    }
            }
            .accessibilityIdentifier("searchSheet")
        }
    }

    /// Feature #61 WI-3: the reader Book Details sheet content,
    /// presented by `ReaderContainerView`'s
    /// `.sheet(isPresented: $showBookDetails)`. Held here so the host
    /// body's `.sheet` closure stays trivial — the same pattern as
    /// `searchSheet`. The sheet dismisses via swipe-down
    /// (its title bar carries a Share button, not a close button —
    /// design `vreader-book-details.jsx`).
    var bookDetailsSheet: some View {
        BookDetailsSheet(
            book: book,
            theme: settingsStore.theme,
            coverPickCoordinator: coverPickCoordinator,
            onExportAnnotations: {
                // Reuse the existing export surface — the annotations
                // panel's Highlights tab carries the export action, the
                // same destination the More-menu's Export row uses.
                // Book Details + the panel share `ReaderContainerView`'s
                // presenter, so the panel is opened from Book Details'
                // `.sheet(onDismiss:)` once this sheet has dismissed —
                // not in the same update (which can drop the panel).
                exportAnnotationsAfterBookDetailsDismiss = true
                showBookDetails = false
            },
            // Feature #101 WI-2b — the Reading time group's inputs: the
            // persisted stats fetched at present-time + the live session
            // display mirrored off the lifecycle helper's bus post.
            readingTimeStats: bookDetailsReadingStats,
            liveSessionDisplay: currentSessionDisplay
        )
    }

    /// Feature #101 WI-2b: bundles the Reading time data wiring —
    /// (a) mirrors `.readerSessionTimeDidChange` (posted ~1/min by the
    /// lifecycle helper) into `currentSessionDisplay` when the payload is
    /// keyed to THIS book; (b) fetches the per-book stats record +
    /// earliest session date when Book details presents. One modifier so
    /// `ReaderContainerView.body` gains a single chain link (it is near
    /// the type-checker's expression-complexity ceiling).
    var bookDetailsReadingTimeMirror: some ViewModifier {
        BookDetailsReadingTimeMirror(
            bookFingerprintKey: book.fingerprintKey,
            persistence: persistenceActor,
            showBookDetails: showBookDetails,
            currentSessionDisplay: Binding(
                get: { currentSessionDisplay },
                set: { currentSessionDisplay = $0 }),
            readingStats: Binding(
                get: { bookDetailsReadingStats },
                set: { bookDetailsReadingStats = $0 })
        )
    }

    // MARK: - Custom Chrome Overlay (bug #62 v3, Feature #60 WI-6b/WI-6c)

    /// Feature #60 WI-6b: the shared top reader chrome. The three shed
    /// actions (Contents / Notes / Display) now live in
    /// `ReaderBottomChrome`, composed per-format inside each container.
    /// WI-6c: `onMore` toggles the anchored `ReaderMorePopover` (the
    /// WI-6b interim `⋯` → settings routing is removed); `moreActive`
    /// draws the design's backdrop tint while the popover is open.
    var readerChromeOverlay: some View {
        ReaderTopChrome(
            theme: settingsStore.theme,
            title: book.title,
            bookmarked: false,
            moreActive: showMorePopover,
            onBack: { dismiss() },
            onSearch: { showSearch = true },
            onBookmark: {
                NotificationCenter.default.post(name: .readerBookmarkRequested, object: nil)
            },
            onMore: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showMorePopover.toggle()
                }
            }
        )
    }

    // MARK: - More-menu Popover (Feature #60 WI-6c)

    /// The anchored More-menu popover, floating above the chrome.
    /// Presented while `showMorePopover` is set; the host's
    /// `.readerMoreMenuActionObservers` modifier handles row taps.
    var readerMorePopoverOverlay: some View {
        ReaderMorePopover(
            theme: settingsStore.theme,
            ttsPlaying: ttsService.state != .idle,
            autoTurnOn: settingsStore.autoPageTurn,
            autoTurnInterval: settingsStore.autoPageTurnInterval,
            // Gate the `Read aloud` row by the book format's `.tts`
            // capability — the row drops for formats without a wired
            // TTS path (PDF). AZW3/MOBI regained `.tts` in feature #57,
            // so they show the row. Same `BookFormat(...).capabilities`
            // lookup the reader settings panel uses (`ReaderContainerView`).
            formatCapabilities: BookFormat(rawValue: book.format.lowercased())?.capabilities,
            // The design anchors the popover just below the top chrome.
            // Chrome height = the Dynamic-Island inset + the ~52pt
            // button row; add a small gap so the notch tucks under the
            // `⋯` button. The prototype's fixed `top: 92` is the
            // equivalent for its fixed-height chrome.
            topInset: ReaderSafeAreaResolver.windowSafeAreaTop + 56,
            onClose: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showMorePopover = false
                }
            }
        )
    }

    /// Routes a tapped More-menu row to the matching reader action.
    /// The popover already posted `row.notification` and dismissed
    /// itself; this is the host-side effect.
    ///
    /// The row → effect decision is `ReaderMoreMenuEffect`, a pure type
    /// pinned by `BookDetailsRouteTests`; this method applies the
    /// `@State` mutation each effect maps to. Feature #61 WI-3 routes
    /// `.bookDetails` to the dedicated Book Details sheet (the
    /// feature-#60 WI-6c interim opened the reader settings panel).
    ///
    /// `.presentAnnotationsExport` opens `HighlightsSheet` on the
    /// Highlights filter, whose trailing slot carries the designed
    /// export action — there is no separate export-picker sheet.
    func handleMoreMenuAction(_ row: ReaderMoreMenuRow) {
        let effect = ReaderMoreMenuEffect(row: row)
        switch effect {
        case .toggleReadAloud:
            startTTS()
        case .toggleAutoPageTurn:
            // The design draws an inline toggle; flipping
            // `autoPageTurn` is live-applied by the paged TXT/MD
            // containers' `onChange` observers.
            settingsStore.autoPageTurn.toggle()
        case .presentBookDetails:
            // Feature #101 WI-2b (Gate-4 r2): clear the previous present's
            // Reading time rows BEFORE the flip so the sheet's first render
            // is built from nil-cleared state — `.onChange(of:
            // showBookDetails)` fires after the flip and is not guaranteed
            // to precede that first render. The mirror's onChange then
            // starts the fresh fetch.
            bookDetailsReadingStats = nil
            showBookDetails = true
        case .presentShareSheet:
            showShareSheet = true
        case .presentAnnotationsExport:
            // Feature #62: route to `HighlightsSheet` (Highlights
            // filter) via the pure routing helper.
            annotationsRoute = AnnotationsSheetRoute.route(forMoreMenuEffect: effect)
        }
    }

    // MARK: - Annotations sheet (feature #62)

    /// Builds the annotations sheet for a route — `TOCSheet` for a
    /// `.toc` route, `HighlightsSheet` for a `.highlights` route. Held
    /// here so `ReaderContainerView`'s `.sheet(item:)` closure stays
    /// trivial (the `searchSheet` / `bookDetailsSheet` pattern).
    @ViewBuilder
    func annotationsSheet(for route: AnnotationsSheetRoute) -> some View {
        switch route {
        case .toc(let initialTab):
            TOCSheet(
                bookTitle: book.title,
                bookFingerprintKey: book.fingerprintKey,
                modelContainer: modelContext.container,
                tocEntries: tocEntries,
                tocDidLoad: tocDidLoad,
                currentLocator: currentLocator,
                spineHrefs: tocSpineHrefs,
                theme: settingsStore.theme,
                initialTab: initialTab,
                onNavigate: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator
                    )
                },
                onNavigateContents: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator,
                        userInfo: [ReaderNavigationIntent.contentsKey: true]
                    )
                },
                onOpenSearch: {
                    // Defer the search sheet to `annotationsRoute`'s
                    // `.sheet(onDismiss:)` — TOCSheet must fully dismiss
                    // first (sibling-sheet hand-off).
                    openSearchAfterAnnotationsDismiss = true
                },
                onDismiss: { annotationsRoute = nil }
            )
        case .highlights(let initialFilter):
            HighlightsSheet(
                bookFingerprintKey: book.fingerprintKey,
                modelContainer: modelContext.container,
                tocEntries: tocEntries,
                theme: settingsStore.theme,
                initialFilter: initialFilter,
                onNavigate: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator
                    )
                },
                onDismiss: { annotationsRoute = nil }
            )
        }
    }
}
