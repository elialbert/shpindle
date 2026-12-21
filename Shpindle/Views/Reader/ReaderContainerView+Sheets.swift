// Purpose: Sheets, deferred setup, and chrome overlay for ReaderContainerView.
// Also hosts the Feature #60 WI-6c More-menu popover composition
// (`readerMorePopoverOverlay`) and its row-action router
// (`handleMoreMenuAction`).
//
// @coordinates-with: ReaderContainerView.swift, ReaderTopChrome.swift,
//   ReaderMorePopover.swift, ShareSheet.swift, SearchView.swift,
//   ReaderSearchCoordinator.swift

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

        startReadAloud(at: nil)
    }

    /// Task 0116: lock-screen controls + now-playing for this book (idempotent).
    @MainActor
    func attachTTSRemote() {
        guard ttsService.remote == nil else { return }
        let key = book.fingerprintKey
        let metadata = TTSNowPlayingMetadata(
            bookTitle: book.title, author: book.author,
            cover: { CustomCoverStore.loadCover(for: key) })
        ttsService.attachRemote(TTSRemoteController(service: ttsService, metadata: metadata))
    }

    /// Task 0126: starts read aloud at `anchor` (a selection), or, when nil, at
    /// the page on screen. EPUB positions carry no UTF-16 offset, so the start
    /// is resolved against the spine spans of the text being read; it used to
    /// fall back to 0, the start of the book.
    @MainActor
    func startReadAloud(at anchor: TTSStartAnchor?) {
        // One pending start at a time; closing the reader cancels it (0232).
        ttsStartTask?.cancel()
        ttsStartTask = Task {
            guard let bookText = await loadTTSBookText(), !Task.isCancelled else { return }
            // Each candidate is tried in turn: one whose href doesn't resolve to
            // a spine with text falls through to the page on screen.
            var candidates: [TTSStartAnchor] = []
            if let anchor {
                candidates.append(anchor)
            } else if let shown = await ttsService.startAnchorProvider?() {
                candidates.append(shown)
            }
            if let locator = currentLocator, let href = locator.epubResourceHref {
                candidates.append(TTSStartAnchor(href: href, progression: locator.progression))
            }
            let offset = candidates.lazy.compactMap { TTSStartOffset.offset(for: $0, in: bookText) }.first
                ?? currentLocator?.charOffsetUTF16 ?? 0
            guard !Task.isCancelled else { return }
            #if DEBUG
            // Task 0133: a phone log shows what the page started with and what is read.
            let ns = bookText.text as NSString
            let spoken = offset < ns.length
                ? ns.substring(with: NSRange(location: offset, length: min(60, ns.length - offset))) : ""
            AppLogger.tts.info("""
                read aloud start: anchor=\(candidates.first?.href ?? "none", privacy: .public) \
                quote="\(String((candidates.first?.quote ?? "").prefix(60)), privacy: .public)" \
                offset=\(offset, privacy: .public) reads="\(spoken, privacy: .public)"
                """)
            #endif
            withAnimation(.easeInOut(duration: 0.2)) {
                ttsService.startReading(text: bookText.text, fromOffset: offset)
            }
        }
    }

    /// The book's read-aloud text, loaded once per reader.
    @MainActor
    private func loadTTSBookText() async -> TTSBookText? {
        if let ttsBookText { return ttsBookText }
        let loaded = await ReaderTTSTextLoader.loadBookText(
            fileURL: resolvedFileURL, format: book.format.lowercased())
        if ttsBookText == nil { ttsBookText = loaded }
        return ttsBookText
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
                        object: locator, userInfo: ReaderNavigationIntent.userInfo(.search)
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
    /// design `shpindle-book-details.jsx`).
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
            }
        )
    }


    // MARK: - Custom Chrome Overlay (bug #62 v3, Feature #60 WI-6b/WI-6c)

    /// Feature #60 WI-6b: the shared top reader chrome. The three shed
    /// actions (Contents / Notes / Display) now live in
    /// `ReaderBottomChrome`, composed per-format inside each container.
    /// WI-6c: `onMore` toggles the anchored `ReaderMorePopover` (the
    /// WI-6b interim `⋯` → settings routing is removed); `moreActive`
    /// draws the design's backdrop tint while the popover is open.
    func readerTopChrome(topSafeArea: CGFloat) -> some View {
        ReaderTopChrome(
            theme: settingsStore.theme,
            topSafeArea: topSafeArea,
            title: book.title,
            bookmarked: bookmarkController?.isPageBookmarked ?? false,
            moreActive: showMorePopover,
            onBack: { dismiss() },
            onSearch: { showSearch = true },
            onBookmark: { toggleBookmark() },
            onMore: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showMorePopover.toggle()
                }
            },
            onBackToUpdates: ReaderVisit.shared.showsBackPill(book.fingerprintKey)
                ? { [key = book.fingerprintKey] in
                    ReaderVisit.shared.backToUpdates(forBook: key)
                    dismiss()
                }
                : nil
        )
    }

    // MARK: - Bookmark button (task 0182)

    /// Makes the bookmark button's controller once, before the format host
    /// mounts. New bookmarks are titled with their chapter (else page label).
    func setUpBookmarks() {
        if let bookmarkController {
            bookmarkController.resume()
            return
        }
        let controller = ReaderBookmarkController(
            bookKey: book.fingerprintKey, store: PersistenceActor(modelContainer: modelContext.container))
        controller.titleForLocator = { locator in
            ReaderBookmarkController.title(
                for: locator, tocEntries: tocEntries, spineHrefs: tocSpineHrefs, pageMap: pageMap)
        }
        bookmarkController = controller
    }

    func toggleBookmark() {
        guard let bookmarkController else { return }
        Task {
            if let result = await bookmarkController.toggle(), result != .failed {
                HapticFeedbackProvider().triggerLightImpact()
            }
        }
    }

    // MARK: - More-menu Popover (Feature #60 WI-6c)

    /// The anchored More-menu popover, floating above the chrome.
    /// Presented while `showMorePopover` is set; the host's
    /// `.readerMoreMenuActionObservers` modifier handles row taps.
    func readerMorePopoverOverlay(topSafeArea: CGFloat) -> some View {
        ReaderMorePopover(
            theme: settingsStore.theme,
            ttsPlaying: ttsService.state != .idle,
            // Gate the `Read aloud` row by the book format's `.tts`
            // capability — the row drops for formats without a wired
            // TTS path (PDF). AZW3/MOBI regained `.tts` in feature #57,
            // so they show the row. Same `BookFormat(...).capabilities`
            // lookup the reader settings panel uses (`ReaderContainerView`).
            formatCapabilities: BookFormat(rawValue: book.format.lowercased())?.capabilities,
            topInset: max(24, topSafeArea) + ReaderTopChrome.controlsHeight + ReaderTopChrome.bottomPadding + 4,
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
        case .presentBookDetails:
            showBookDetails = true
        case .presentShareSheet:
            showShareSheet = true
        case .presentAnnotationsExport:
            // Feature #62: route to `HighlightsSheet` (Highlights
            // filter) via the pure routing helper.
            annotationsRoute = AnnotationsSheetRoute.route(forMoreMenuEffect: effect)
        case .presentReportProblem:
            presentReportProblem()
        }
    }

    /// Task 0190: the sheet carries the book id/title and place; nothing is sent until Send.
    func presentReportProblem() {
        let diagnostics = shpindexSync?.diagnostics
        let context = ReportContext(
            entry: "reader", bookID: book.fingerprintKey, bookTitle: book.title,
            format: book.format.lowercased(), locator: currentLocator.map(ReportContext.locatorSummary))
        reportModel = ReportProblemModel(context: context) { note, context in
            await diagnostics?.submitReport(note: note, context: context) ?? .signedOut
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
                pageMap: pageMap,
                onGoToFraction: { fraction in
                    NotificationCenter.default.post(name: .readerGoToFraction, object: fraction)
                },
                onNavigate: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator,
                        // TOCSheet's `onNavigate` is its bookmarks tab.
                        userInfo: ReaderNavigationIntent.userInfo(.bookmark)
                    )
                },
                onNavigateContents: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator,
                        userInfo: ReaderNavigationIntent.userInfo(.contents)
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
                bookTitle: book.title,
                bookAuthor: book.author,
                spineHrefs: tocSpineHrefs,
                theme: settingsStore.theme,
                initialFilter: initialFilter,
                bookmarks: bookmarkController?.bookmarks ?? [],
                currentLocator: currentLocator,
                currentVisibleRange: currentVisibleRange,
                onNavigate: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator,
                        userInfo: ReaderNavigationIntent.userInfo(.annotation)
                    )
                },
                onBookmarkJump: { locator in
                    NotificationCenter.default.post(
                        name: .readerNavigateToLocator, object: locator,
                        userInfo: ReaderNavigationIntent.userInfo(.bookmark)
                    )
                },
                onDismiss: { annotationsRoute = nil }
            )
        }
    }
}
