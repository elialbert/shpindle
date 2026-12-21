// Purpose: Main library view displaying the user's book collection,
// re-skinned for feature #60 visual identity v2 (WI-9 — container pass).
//
// The container shell follows the design `LibraryScreen` in
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-library.jsx`:
// a warm-paper backdrop, a row of circular pill buttons in place of
// the system toolbar, a 36pt Source Serif 4 title with a `{N} books ·
// {M} reading` subtitle, a toggleable search bar, a horizontal
// "Continue reading" rail, and the grid/list body.
//
import SwiftUI
import QuartzCore
import UIKit

import UniformTypeIdentifiers

/// Main library view for the book collection.
struct LibraryView: View {
    // NOTE: several `@State` / `@Environment` members below are
    // `internal` (no `private`) rather than `private` so the
    // `LibraryView+Body.swift` extension file (grid / list / context
    // menu) can read them. This mirrors `ReaderContainerView`'s split
    // with `ReaderContainerView+Sheets.swift`.
    @Environment(\.modelContext) var modelContext
    @State var viewModel: LibraryViewModel
    @State var bookToDelete: LibraryBookItem?
    @State var bookForInfo: LibraryBookItem?
    @State var bookToShare: LibraryBookItem?
    @State var isShowingImporter = false
    @State private var isShowingSettings = false
    @State private var isShowingShpindexLibrary = false
    @State private var openSharedLibraryAfterUpdates = false
    @State private var isShowingUpdates = false
    /// Task 0247: the Updates row to reopen on after Back to Updates.
    @State private var updatesFocus: UUID?
    /// Task 0247: the conversation the visited note was shown from.
    @State private var updatesConversation: UpdateConversationRoute?
    /// Feature #60 WI-9: raw search text. Empty unless the search bar
    /// is open and the user has typed. `LibraryContainerModel` trims it.
    @State private var searchQuery: String = ""
    /// Feature #60 WI-9: whether the toggleable search bar is shown.
    @State private var isSearchVisible: Bool = false
    /// Owns the custom-cover PhotosPicker flow (feature #61 WI-2): the
    /// picker state plus a coverVersion counter the card / row / rail
    /// views observe. Not `private` — `LibraryView+Body.swift` reads it.
    @State var coverPickCoordinator = CoverPickCoordinator()
    /// Tracks NavigationStack path so the library chrome can hide during push transitions.
    @State private var navigationPath = NavigationPath()
    /// Set before appending to navigationPath so the chrome hides before the push animation starts (bug #72).
    @State private var isPushingReader = false
    /// Task 0185: bumped on each return from the reader (and, task 0195, on
    /// each return to the foreground); restarts the deferred web-view refill
    /// (`.task(id:)` cancels the previous one).
    @State private var prewarmRefillRequest = 0
    /// Task 0185: the launch prewarm runs once. The `.task` below re-runs
    /// each time the library reappears; returns use `prewarmRefillRequest`.
    @State private var didLaunchPrewarm = false
    /// Task 0205: a cold launch that will reopen the book left open covers the
    /// library (no spinner, no library flash) until that reader is closed.
    @State private var isRestoringOpenBook = LibraryView.startRestoreIfPending()
    /// Task 0205: a reader just closed; the next refill records `readerClosed` first.
    @State private var readerClosedMarkPending = false
    /// Task 0205: the last reader theme, the colour the restore cover takes.
    @AppStorage(ReaderSettingsStore.themeKey) private var persistedReaderTheme: String?
    @Environment(\.shpindexSync) private var shpindexSync
    @Environment(\.updateCenter) private var updateCenter
    @Environment(\.scenePhase) private var scenePhase

    init(viewModel: LibraryViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                LibraryCardTokens.shellBackground
                    .ignoresSafeArea()

                if isRestoringOpenBook {
                    // Under the cover drawn below: keeps the library out of the stack.
                    Color(uiColor: ReaderThemeV2(legacyOrNew: persistedReaderTheme).backgroundColor)
                        .ignoresSafeArea()
                } else if viewModel.isInitialLoad {
                    ProgressView()
                        .controlSize(.large)
                        .accessibilityIdentifier("libraryLoadingIndicator")
                } else {
                    libraryContent
                        #if DEBUG
                        .onAppear { if navigationPath.isEmpty { ReaderRenderRecorder.libraryShown() } }
                        #endif
                }
            }
            .navigationBarHidden(true)
            .overlay(alignment: .bottom) { transientToast }
            // Task 0152: in the dark appearance the whole library (covers, the
            // Continue reading rail, titles, pills, progress, badges, toast)
            // dims with the screen by the low-light rule. One black layer over
            // the root screen only, so the pushed reader is not dimmed twice.
            .lowLightDimmed(.overlay)
            // Task 0214: above the dimmer, like the reader it stands in for.
            .overlay {
                if isRestoringOpenBook {
                    LibraryRestoreCover(theme: ReaderThemeV2(legacyOrNew: persistedReaderTheme))
                }
            }
            .navigationDestination(for: LibraryBookItem.self) { book in
                ReaderContainerView(book: book)
            }
            .refreshable {
                await viewModel.refresh()
            }
            .task {
                // Task 0205: a launch reopening an EPUB starts its web views now,
                // so the WebContent process boots while the books load and the
                // book parses. Not in `App.init`: that runs before
                // UIApplicationMain, and web views made there crashed UIKit's
                // touch handling later (perf run, 2026-12-13).
                if isRestoringOpenBook { ReaderWebViewPrewarm.restoreStarting(bookKey: OpenBookRestore().openBookKey) }
                await viewModel.loadBooks()
                restoreOpenBookIfNeeded()
                if let launch = ReaderPerformance.launchStarted {
                    ReaderPerformance.libraryReadyMs = (CACurrentMediaTime() - launch) * 1000
                    if let cpu = ReaderPerformance.launchCPU {
                        ReaderPerformance.libraryMainCPUMs =
                            Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1_000_000
                    }
                    ReaderPerformance.launchStarted = nil
                    // Task 0205: the launch footprint with only the library up.
                    if navigationPath.isEmpty { ReaderMemoryMarks.record(.library) }
                }
                // Task 0185: start the reader's web views once the books are on
                // screen. The first web view sets WebKit up on the main thread
                // (~100-200 ms on the simulator), which must not hold back that
                // frame. Skipped when a reader is already open (restore, tap).
                guard !didLaunchPrewarm else { return }
                didLaunchPrewarm = true
                await ReaderWebViewPrewarm.launchPrewarm(
                    formats: { viewModel.books.map(\.format) },
                    isLibraryShowing: { navigationPath.isEmpty }
                )
            }
            // Task 0185: refill after the pop animation and the closed reader's
            // web views are gone, not during them. Task 0195: the same refill
            // runs on return to the foreground. Both are checked when they fire:
            // skipped when a reader opened in the meantime or the app went to
            // the background (whose drain must stay).
            .task(id: prewarmRefillRequest) {
                guard prewarmRefillRequest > 0 else { return }
                do { try await Task.sleep(for: ReaderWebViewPrewarm.readerClosedDelay) } catch { return }
                ReaderWebViewPrewarm.refill(
                    formats: viewModel.books.lazy.map(\.format),
                    isLibraryShowing: navigationPath.isEmpty,
                    isAppInBackground: UIApplication.shared.applicationState == .background
                )
                // Task 0205: the footprint once the closed reader is gone. Task 0209:
                // after its close save lets go; the refilled web-view pool counts (the
                // library's real footprint, and the cost the pool earns).
                guard readerClosedMarkPending, navigationPath.isEmpty else { return }
                if await ReaderMemoryMarks.readerClosedSettled(isLibraryShowing: { navigationPath.isEmpty }) {
                    readerClosedMarkPending = false
                }
            }
            // Task 0195: no idle WebContent processes in the background; the
            // pool fills again once the app is active with the library showing.
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: ReaderWebViewPrewarm.appEnteredBackground()
                case .active: prewarmRefillRequest += 1
                default: break
                }
            }
            .onChange(of: navigationPath) { _, newPath in
                if !newPath.isEmpty {
                    viewModel.cancelPendingOpen()
                    // Task 0209: a reader opened before the last close's mark; that close is unmeasured.
                    readerClosedMarkPending = false
                }
                // Reset chrome visibility when returning from reader (bug #72)
                if newPath.isEmpty {
                    NotificationCenter.default.post(name: .readerPopped, object: nil)
                    isPushingReader = false
                    isRestoringOpenBook = false
                    endRestorePicture()
                    readerClosedMarkPending = true
                    OpenBookRestore().clear()
                    prewarmRefillRequest += 1
                    // Task 0247: Back to Updates closed the visited book; the sheet comes back.
                    if let reopen = ReaderVisit.shared.takeReopenRequest() {
                        updatesFocus = reopen.entryId
                        if updatesConversation?.entryId != reopen.entryId { updatesConversation = nil }
                        isShowingUpdates = true
                    }
                }
            }
            .onChange(of: isShowingShpindexLibrary) { _, showing in
                if showing { viewModel.cancelPendingOpen() }
            }
            .onChange(of: isShowingUpdates) { _, showing in
                if showing { viewModel.cancelPendingOpen() }
            }
            .onChange(of: coverPickCoordinator.isPickerPresented) { _, showing in
                if showing { viewModel.cancelPendingOpen() }
            }
            .onChange(of: isShowingSettings) { _, showing in
                if showing { viewModel.cancelPendingOpen() }
            }
            .onChange(of: isShowingImporter) { _, showing in
                if showing { viewModel.cancelPendingOpen() }
            }
            .onChange(of: bookForInfo?.id) { _, id in
                if id != nil { viewModel.cancelPendingOpen() }
            }
            .onChange(of: bookToShare?.id) { _, id in
                if id != nil { viewModel.cancelPendingOpen() }
            }
            .onChange(of: viewModel.isEmpty) { _, isEmpty in
                // When the last book is removed, the Search pill is
                // dropped from the nav bar — clear any open search so
                // a re-import in the same session doesn't return with
                // the search bar unexpectedly expanded (Gate 4 round 2).
                if isEmpty {
                    isSearchVisible = false
                    searchQuery = ""
                }
            }
            .modifier(LibraryViewObservers(
                viewModel: viewModel,
                isPushingReader: $isPushingReader,
                navigationPath: $navigationPath
            ))
            .modifier(LibraryViewSheets(
                viewModel: viewModel,
                bookToDelete: $bookToDelete,
                bookForInfo: $bookForInfo,
                bookToShare: $bookToShare,
                isShowingImporter: $isShowingImporter,
                isShowingSettings: $isShowingSettings,
                coverPickCoordinator: coverPickCoordinator
            ))
            .sheet(isPresented: $isShowingUpdates, onDismiss: {
                updatesFocus = nil
                // Present the Shpindex sheet only once the updates sheet is gone: two sheets
                // changed in one transaction can drop the second.
                if openSharedLibraryAfterUpdates {
                    openSharedLibraryAfterUpdates = false
                    isShowingShpindexLibrary = true
                }
            }) {
                if let updateCenter {
                    UpdateCenterView(
                        center: updateCenter,
                        books: viewModel.books,
                        onOpenBook: { book in
                            isShowingUpdates = false
                            tapBook(book)
                        },
                        onOpenAnnotation: { book, route in
                            // The reader takes this when it appears (task 0245) and visits the
                            // note (task 0247).
                            TeammateAnnotationLinkCenter.shared.request(
                                TeammateAnnotationLink(fingerprintKey: book.fingerprintKey, note: route.note, entryId: route.entryId))
                            updatesConversation = route
                            isShowingUpdates = false
                            tapBook(book)
                        },
                        focusEntry: updatesFocus,
                        focusConversation: updatesConversation,
                        onOpenSharedLibrary: {
                            openSharedLibraryAfterUpdates = true
                            isShowingUpdates = false
                        }
                    )
                }
            }
            .shpindexLibrarySheet(
                isPresented: $isShowingShpindexLibrary,
                onImported: { await viewModel.refresh(force: true) },
                onOpen: { openBook($0) }
            )
        }
    }

    // MARK: - Toast (task 0128)

    @ViewBuilder
    private var transientToast: some View {
        if let message = viewModel.transientMessage {
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 24)
                .padding(.horizontal, 24)
                .transition(.opacity)
                .accessibilityIdentifier("libraryToast")
                .task(id: message) {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    // Only this toast's own message: a newer one has its own timer.
                    if viewModel.transientMessage == message { viewModel.clearTransientMessage() }
                }
        }
    }

    // MARK: - Constants

    static let importableTypes: [UTType] = {
        var types: [UTType] = [.epub, .pdf]
        // AZW3/MOBI — no system UTType, use generic binary data.
        if let mobi = UTType("com.amazon.mobi8-ebook") {
            types.append(mobi)
        }
        // Accept generic data so .azw3/.mobi/.azw aren't filtered out
        types.append(.data)
        return types
    }()

    // MARK: - Container composition (feature #60 WI-9)

    /// The re-skinned container shell — nav bar, title, subtitle,
    /// optional search bar, filter chips, then the scrollable region
    /// holding the optional Continue-reading rail + the grid/list body.
    ///
    /// The nav bar and title stay mounted in the empty library.
    /// The empty-state CTA replaces
    /// the grid / list body.
    private var libraryContent: some View {
        VStack(spacing: 0) {
            navBar
            titleBlock

            if viewModel.isEmpty {
                emptyState
            } else {
                if isSearchVisible {
                    LibrarySearchBar(query: $searchQuery)
                        .padding(.bottom, 12)
                }

                if displayedBooks.isEmpty {
                    // A query with no match: say so instead of a blank page (task 0234).
                    ContentUnavailableView.search(text: searchQuery)
                        .accessibilityIdentifier("librarySearchNoResults")
                } else {
                    scrollableBody
                }
            }
        }
    }

    /// Pure derivation layer for the current search + filter state.
    /// Not `private` — `LibraryView+Body.swift` (the grid/list/context-
    /// menu extension) reads it.
    var containerModel: LibraryContainerModel {
        LibraryContainerModel(
            searchQuery: searchQuery
        )
    }

    /// Books visible in the grid / list under the active filter + query.
    /// Not `private` — consumed by `LibraryView+Body.swift`.
    var displayedBooks: [LibraryBookItem] {
        containerModel.matchingBooks(in: viewModel.books)
    }

    /// The re-skinned nav-bar pill row. Hidden during a reader push
    /// (`isPushingReader`) so the custom chrome does not flicker over
    /// the push transition — the re-skin's equivalent of bug #72's
    /// pre-#60 `.toolbar(isPushingReader ? .hidden : .visible)`.
    private var navBar: some View {
        LibraryNavBar(
            viewMode: viewModel.viewMode,
            isSearchEnabled: !viewModel.isEmpty,
            onSettings: { isShowingSettings = true },
            onSearchToggle: {
                isSearchVisible.toggle()
                // Clearing the query on collapse keeps the grid from
                // staying filtered by a no-longer-visible search.
                if !isSearchVisible { searchQuery = "" }
            },
            onShpindexLibrary: { isShowingShpindexLibrary = true },
            onViewModeToggle: { viewModel.toggleViewMode() },
            onImport: { isShowingImporter = true },
            unreadUpdates: updateCenter?.unreadCount ?? 0,
            onUpdates: updateCenter == nil ? nil : { isShowingUpdates = true }
        )
        .padding(.top, 6)
        .opacity(isPushingReader ? 0 : 1)
    }

    /// 36pt Source Serif 4 "Library" title + the `{N} books · {M} reading`
    /// taupe subtitle — design `LibraryScreen` title block.
    private var titleBlock: some View {
        let counts = containerModel.subtitleCounts(for: viewModel.books)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Library")
                .font(LibraryCardTokens.serifTitleFont(
                    size: LibraryCardTokens.titleFontSize
                ))
                .fontWeight(.semibold)
                .foregroundStyle(LibraryCardTokens.ink)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)

            Text(subtitleText(for: counts))
                .font(.system(size: LibraryCardTokens.subtitleFontSize))
                .foregroundStyle(LibraryCardTokens.subText)
                .padding(.bottom, 16)
                .accessibilityIdentifier("librarySubtitle")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, LibraryCardTokens.shellContentPadding)
    }

    /// The `{N} books · {M} reading` subtitle string. Pluralized so a
    /// single-book library doesn't read "1 books".
    private func subtitleText(
        for counts: LibraryContainerModel.SubtitleCounts
    ) -> String {
        let bookWord = counts.total == 1 ? "book" : "books"
        return "\(counts.total) \(bookWord) · \(counts.reading) reading"
    }

    /// The scrollable region — the optional Continue-reading rail and
    /// the "All books" sort header above the grid / list body. Grid
    /// mode scrolls via a `ScrollView` + `LazyVGrid`; list mode is a
    /// native `List` (so `.swipeActions` swipe-to-delete survives the
    /// re-skin — see `LibraryView+Body.swift`).
    @ViewBuilder
    private var scrollableBody: some View {
        switch viewModel.viewMode {
        case .grid:
            ScrollView {
                VStack(spacing: 0) {
                    continueReadingRail
                    LibrarySectionHeader(sortOrder: $viewModel.sortOrder)
                    gridBody
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        case .list:
            listBody
        }
    }

    /// The Continue-reading rail — shown only under `.allBooks` with no
    /// query (design parity) AND when at least one book is in progress.
    @ViewBuilder
    var continueReadingRail: some View {
        if containerModel.showsContinueReadingRail {
            let inProgress = containerModel
                .continueReadingBooks(in: viewModel.books)
            if !inProgress.isEmpty {
                ContinueReadingRail(
                    books: sortedContinueReading(inProgress),
                    coverVersion: coverPickCoordinator.coverVersion,
                    onOpen: tapBook
                )
            }
        }
    }

    /// Continue-reading cards ordered most-recently-read first — the
    /// design sorts the rail by `lastRead`. Books with no last-read
    /// timestamp sort after those that have one.
    private func sortedContinueReading(
        _ books: [LibraryBookItem]
    ) -> [LibraryBookItem] {
        books.sorted { lhs, rhs in
            switch (lhs.lastReadAt, rhs.lastReadAt) {
            case let (l?, r?): return l > r
            case (_?, nil):    return true
            case (nil, _?):    return false
            case (nil, nil):
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                    == .orderedAscending
            }
        }
    }


    // MARK: - Navigation (bug #72)

    /// Cold launch: reopen the book that was open when the app died.
    /// Runs once per process; the library stays underneath so back works.
    /// Task 0205: the reader is pushed without animation, straight over the
    /// restore cover, so the library never shows first. The book is marked as
    /// loading again until the restored reader survives (crash-loop guard).
    private func restoreOpenBookIfNeeded() {
        guard !Self.didAttemptRestore else { return }
        Self.didAttemptRestore = true
        guard OpenBookRestore.isEnabled(arguments: ProcessInfo.processInfo.arguments),
              let book = OpenBookRestore().restorableBook(in: viewModel.books),
              book.isReadable else {
            isRestoringOpenBook = false
            endRestorePicture()
            return
        }
        OpenBookRestore().markRestoring(book.fingerprintKey)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { openBook(book, restoring: true) }
        // The cover stays under the reader until it closes (`navigationPath`
        // empty): swapping the library in under an opening reader would lay
        // the stack out again while the reader places its saved page.
    }

    /// Whether this launch will try to reopen a book (read before the library loads).
    private static func restoreIsPendingAtLaunch() -> Bool {
        !didAttemptRestore
            && OpenBookRestore.isEnabled(arguments: ProcessInfo.processInfo.arguments)
            && OpenBookRestore().isPending
    }

    @MainActor private static var didAttemptRestore = false

    /// `restoreIsPendingAtLaunch`, and (task 0214) the picture of the page for the
    /// restore cover, looked up once while the first frame is built.
    private static func startRestoreIfPending() -> Bool {
        let pending = restoreIsPendingAtLaunch()
        if pending { OpenSnapshotLaunchPicture.shared.prepareOnce(book: OpenBookRestore().openBookKey) }
        return pending
    }

    /// The restore is over or did not happen: drop the picture and its marks.
    private func endRestorePicture() {
        OpenSnapshotLaunchPicture.shared.release()
        OpenRestoreTimeline.reset()
    }

    /// Hides the library chrome before pushing to the reader. Only rows
    /// whose file is on this device open; others explain what to do.
    /// Not `private` — `LibraryView+Body.swift`'s grid/list buttons call it.
    /// A tap on a grid card or list row. A not-downloaded book downloads first (task 0128).
    func tapBook(_ book: LibraryBookItem) {
        Task { await viewModel.tapBook(book) { openBook($0) } }
    }

    func openBook(_ book: LibraryBookItem, restoring: Bool = false) {
        guard book.isReadable else {
            viewModel.setError("This book's file isn't on this device. Import the file again to read it.")
            return
        }
        if book.format.lowercased() == "epub" {
            ReaderOpenTrace.begin(book: book, restoring: restoring)
        }
        // Task 0111 (§23.8 rule 2): settings pulled from another device take
        // effect as a book opens, before the reader reads them.
        shpindexSync?.prefs?.applyStaged(reason: .bookOpen)
        isPushingReader = true
        navigationPath.append(book)
    }
}
