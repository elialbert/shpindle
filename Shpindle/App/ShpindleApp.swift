import SwiftUI
import SwiftData
import UIKit
import QuartzCore

@main
@MainActor
struct ShpindleApp: App {
    @AppStorage(ReaderSettingsStore.themeKey) private var persistedReaderTheme: String?

    private let modelContainer: ModelContainer?
    private let initError: String?
    /// Cached content view to avoid recreating the ViewModel on every `body` evaluation.
    private let contentView: ContentView?
    /// App configuration resolved from build settings.
    private let appConfig: AppConfiguration
    /// Live PersistenceActor — exposed via SwiftUI Environment for sub-screens
    /// that need direct access without protocol wrapping.
    private let persistenceActor: PersistenceActor?
    @State private var shpindexSync: ShpindexSyncCoordinator?
    @State private var updateCenter: UpdateCenter?
    /// Task 0180: records reading sessions and the first-open reading status.
    private let readingSessions: ReadingSessionRecorder?
    @Environment(\.scenePhase) private var scenePhase

    /// Live BookImporter — exposed via SwiftUI Environment for the Shpindex
    /// library. Nil if the SwiftData container failed to construct.
    private let bookImporterRef: (any BookImporting)?

    /// Routes incoming `file://` URLs from iOS Share Sheet / "Open in Shpindle"
    /// to the BookImporter (Feature #59 WI-2). Nil if the SwiftData container
    /// failed to construct (the `bookImporterRef` we depend on is also nil in
    /// that case). `.onOpenURL` is wired in `body` below.
    @MainActor private let fileURLRouter: FileURLImportRouter?

    #if DEBUG
    /// Parsed launch argument overrides for UI testing.
    private let testConfig: TestLaunchConfig
    /// DebugBridge for the shpindle-debug:// URL scheme. Set synchronously
    /// in `init()` so .onOpenURL can dispatch to it without a swap race.
    /// Optional because init can fail (corrupt DB path) before the bridge
    /// is built; in that case the URL handler no-ops.
    private let debugBridge: DebugBridge?
    #endif

    init() {
        ReaderPerformance.launchStarted = CACurrentMediaTime()
        ReaderPerformance.launchCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        // Task 0205: give back caches and idle web views when iOS warns.
        ReaderMemoryPressure.shared.start()
        // Task 0208: a launch reopening an EPUB starts its web views when the scene connects.
        ReaderWebViewPrewarm.startPoolWhenTheSceneConnects()
        Task.detached(priority: .utility) { LegacyWebDAVCleanup.run() }
        let resolvedConfig = AppConfiguration()
        self.appConfig = resolvedConfig
        FeatureFlags.shared.configure(environment: resolvedConfig.environment)

        #if DEBUG
        if ReaderPerformance.isBenchmarking { MainRunLoopTrace.start() }
        let config = TestLaunchConfig.parse(ProcessInfo.processInfo.arguments)
        self.testConfig = config
        ReaderTapZoneRouter.installInactiveTapHook(arguments: ProcessInfo.processInfo.arguments)

        // --seed-corrupt-db: simulate database init failure for error screen tests
        if config.seedCorruptDB {
            self.modelContainer = nil
            self.initError = "The library database could not be opened. It may need to be reset."
            self.contentView = nil
            self.persistenceActor = nil
            self.bookImporterRef = nil
            self.fileURLRouter = nil
            self.debugBridge = nil
            self.readingSessions = nil
            return
        }
        #endif

        do {
            let schema = Schema(SchemaV18.models)

            #if DEBUG
            // Use in-memory store for UI testing to ensure clean state
            // BETWEEN launches — except when the test deliberately
            // exercises terminate-then-relaunch persistence (`.positionTest`
            // for the first launch, `.keepExisting` for the second). Those
            // seeds need a disk-backed store so SwiftData rows survive
            // process termination. Bug #151 (GH #423): in-memory store dies
            // on `app.terminate()`, so the `.keepExisting` second launch
            // saw an empty library.
            //
            // Whitelisted by explicit seed flags rather than inferred by
            // exclusion so future seed enums default to in-memory (the
            // safer test-isolation default) rather than silently picking
            // up disk-backed cross-method state.
            let modelConfig: ModelConfiguration
            if config.isUITesting {
                let needsDiskBackedStore = config.seedEPUBFixture
                    || config.seedMultiChapterEPUB
                    || config.seedReaderRender
                    || config.seedKeepExisting
                modelConfig = needsDiskBackedStore
                    ? ModelConfiguration()
                    : ModelConfiguration(isStoredInMemoryOnly: true)
            } else {
                modelConfig = ModelConfiguration()
            }
            #else
            let modelConfig = ModelConfiguration()
            #endif

            // Bug #186 / GH #633: build the container via the factory,
            // which skips `ShpindleMigrationPlan` on a fresh install. There
            // is no store to migrate on first launch, and applying the plan
            // forces SwiftData to materialize SchemaV1–V5 on the main
            // thread here in `init()` — the multi-second first-launch
            // freeze. Existing installs still get the plan (their store
            // file already exists on disk).
            let container = try ModelContainerFactory.makeContainer(
                schema: schema,
                configuration: modelConfig
            )
            self.modelContainer = container
            self.initError = nil

            #if DEBUG
            // Seed test data before creating the ViewModel to avoid race with LibraryView.loadBooks().
            // Uses Task.detached + semaphore to block init until seeding completes.
            // Bounded timeout prevents indefinite hang if seeding fails.
            if config.isUITesting {
                // Bug #152 (GH #426): clear UserDefaults state BEFORE
                // any production view reads it. `--reset-preferences`
                // is opt-in: tests that want a deterministic empty
                // state pass it. Tests for saved preferences leave it off.
                // Done synchronously on the calling thread because
                // `removeObject(forKey:)` doesn't need the persistence
                // actor and we want the wipe to happen before any
                // ViewModel reads the keys at view-init time.
                if config.seedResetPreferences {
                    TestSeeder.clearKnownPreferences()
                }

                // Feature #45 WI-4c: seed EPUB layout preference into
                // UserDefaults BEFORE any ReaderSettingsStore inits read
                // from it. Tests that need paged-mode reader use this
                // instead of driving the SwiftUI segmented Picker, which
                // doesn't transition state under XCUITest (iOS 26.5).
                // Done AFTER --reset-preferences so the layout override
                // isn't immediately wiped.
                // Task 0108: `--seed-reading-speed` gives the time-left
                // estimator a warmed-up global speed so a UI test can see
                // the readout without reading for real.
                if ProcessInfo.processInfo.arguments.contains("--seed-reading-speed") {
                    let seeded = StoredReadingSpeed(charsPerMinute: 1500, samples: 20)
                    if let data = try? JSONEncoder().encode(seeded) {
                        UserDefaults.standard.set(data, forKey: ReadingSpeedStore.globalKey)
                    }
                }

                if let layout = config.defaultEPUBLayout {
                    UserDefaults.standard.set(
                        layout.rawValue,
                        forKey: ReaderSettingsStore.epubLayoutKey
                    )
                }

                // Feature #45 WI-4e: swap AVSpeechSynthesizer for the
                // XCUITest mock at TTSService construction time. Real
                // AVSpeechSynthesizer doesn't transition to .speaking
                // under XCUITest headless on iPhone 17 Pro Sim. Write
                // unconditionally (both branches) so a prior launch's
                // value in the same process doesn't leak.
                TTSTestOverride.useMockSynthesizer = config.ttsTestMode

                let persistence = PersistenceActor(modelContainer: container)
                let seedConfig = config
                let semaphore = DispatchSemaphore(value: 0)
                Task.detached {
                    if seedConfig.seedEmpty {
                        await TestSeeder.clearAllBooks(persistence: persistence)
                    } else if seedConfig.seedEPUBFixture {
                        await TestSeeder.seedMiniEPUB(persistence: persistence)
                    } else if seedConfig.seedMultiChapterEPUB {
                        await TestSeeder.seedMultiChapterEPUB(persistence: persistence)
                        if ProcessInfo.processInfo.arguments.contains(TestSeeder.positionOfferArgument) {
                            await TestSeeder.seedPositionOffer(persistence: persistence)
                        }
                    } else if seedConfig.seedReaderRender {
                        await TestSeeder.seedReaderRender(persistence: persistence)
                        if let path = ProcessInfo.processInfo.environment["SHPINDLE_PERF_FIXTURE"] {
                            await TestSeeder.seedPerformanceFixture(path: path, persistence: persistence)
                        }
                        if ProcessInfo.processInfo.arguments.contains(TestSeeder.performancePDFArgument) {
                            await TestSeeder.seedPerformancePDF(persistence: persistence)
                        }
                    } else if seedConfig.seedKeepExisting {
                        // Task 0127: a relaunch may lay the book out anew.
                        TestSeeder.applyRenderFontSizeOverride()
                    } else if seedConfig.seedTwoBooks {
                        await TestSeeder.seedTwoBooks(persistence: persistence)
                    } else if seedConfig.seedBooks {
                        await TestSeeder.seedBooks(persistence: persistence)
                        if ProcessInfo.processInfo.arguments.contains(TestSeeder.inProgressArgument) {
                            await TestSeeder.seedInProgress(persistence: persistence)
                        }
                    }
                    if ProcessInfo.processInfo.arguments.contains(TestSeeder.updateCenterArgument) {
                        await TestSeeder.seedUpdateCenter(persistence: persistence)
                    }
                    semaphore.signal()
                }
                // The render fixture's first seed after an install can pass 5 s
                // on a loaded machine (task 0051).
                let seedTimeout = config.seedReaderRender ? 60.0 : 5.0
                let waitResult = semaphore.wait(timeout: .now() + seedTimeout)
                if waitResult == .timedOut {
                    assertionFailure("Test seeding timed out after \(seedTimeout) seconds")
                }
            }
            #endif

            let persistence = PersistenceActor(modelContainer: container)
            let booksDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ImportedBooks", isDirectory: true)
            let importer = BookImporter(
                persistence: persistence,
                sandboxBooksDirectory: booksDir
            )

            let libraryViewModel = LibraryViewModel(
                persistence: persistence,
                importer: importer,
                preferenceStore: UserDefaultsPreferenceStore()
            )
            #if DEBUG
            // UI tests keep reading stats in memory, like their library.
            let statsDirectory = config.isUITesting ? nil : ReadingStatsStore.appSupportDirectory()
            #else
            let statsDirectory = ReadingStatsStore.appSupportDirectory()
            #endif
            let readingStats = ReadingStatsStore(directory: statsDirectory, resolver: persistence)
            #if DEBUG
            let shpindex = ProcessInfo.processInfo.arguments.contains(ShpindexFixtureServer.launchArgument)
                ? ShpindexFixtureServer.coordinator(store: persistence)
                : ShpindexSyncCoordinator(store: persistence, readingStats: readingStats)
            #else
            let shpindex = ShpindexSyncCoordinator(store: persistence, readingStats: readingStats)
            #endif
            let recorder = ReadingSessionRecorder(store: readingStats)
            // §24.1: each write belongs to the account signed in when it happened.
            recorder.owner = { [weak shpindex] in shpindex?.readingStatsOwner ?? .active }
            recorder.pushInBackground = { [weak shpindex] in
                guard let task = shpindex?.flushPendingPush(reason: "reading session", force: true) else { return }
                let backgroundTask = BackgroundTaskGuard(name: "Reading session push")
                Task {
                    await task.value
                    backgroundTask.end()
                }
            }
            self.readingSessions = recorder
            libraryViewModel.importKindle = { try await ShpindexKindleImport(sync: shpindex).upload($0) }
            let deviceLibrary = ShpindexDeviceLibrary(sync: shpindex, store: persistence, importer: importer)
            shpindex.attachDeviceLibrary(deviceLibrary)
            shpindex.attachDiagnostics(DiagnosticsUploadController())
            // Task 0218: a network change (Tailscale coming up) flushes buffered changes.
            shpindex.startNetworkMonitoring()
            libraryViewModel.willDeleteBook = { await deviceLibrary.recordLocalDelete(fingerprintKey: $0) }
            libraryViewModel.removeDownloadHandler = { await deviceLibrary.removeDownloadOutcome(fingerprintKey: $0) }
            libraryViewModel.downloadBookHandler = { await deviceLibrary.downloadBook(fingerprintKey: $0) }
            self.contentView = ContentView(viewModel: libraryViewModel)
            self.persistenceActor = persistence
            _shpindexSync = State(initialValue: shpindex)
            let updates = UpdateCenter(store: persistence)
            shpindex.attachUpdateCenter(updates)
            _updateCenter = State(initialValue: updates)
            self.bookImporterRef = importer
            // Feature #59 WI-2: route incoming file:// URLs from iOS Share
            // Sheet / "Open in Shpindle" to the just-constructed importer.
            // Unsupported types and failed imports show the library's error alert (task 0234).
            self.fileURLRouter = FileURLImportRouter(
                bookImporter: importer,
                importKindle: { await libraryViewModel.importFiles([$0]) },
                reportUnknownExtension: { ext in
                    libraryViewModel.setError(LibraryViewModel.unsupportedFileMessage(extension: ext))
                },
                reportImportFailure: { error in
                    libraryViewModel.setError(ErrorMessageAuditor.sanitize(error))
                }
            )

            #if DEBUG
            // Build the DebugBridge synchronously. The struct is
            // @MainActor-isolated, so init() runs on the main actor and
            // we can construct the @MainActor DebugBridge directly with
            // no isolation gymnastics.
            self.debugBridge = DebugBridge(
                context: RealDebugBridgeContext(
                    persistence: persistence,
                    importer: importer
                )
            )
            #endif
        } catch {
            self.modelContainer = nil
            // Sanitize: don't expose raw file paths or internal details to the user.
            self.initError = Self.sanitizedErrorMessage(error)
            self.contentView = nil
            self.persistenceActor = nil
            self.bookImporterRef = nil
            self.fileURLRouter = nil
            self.readingSessions = nil
            #if DEBUG
            self.debugBridge = nil
            #endif
        }
    }

    var body: some Scene {
        WindowGroup {
            appContent
                .environment(\.shpindexSync, shpindexSync)
                .environment(\.updateCenter, updateCenter)
                .environment(\.readingSessions, readingSessions)
                .task { shpindexSync?.requestSync(reconcileLibrary: true) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        // Task 0111 (§23.8 rule 2): pulled settings apply on foreground,
                        // unless a book is on screen.
                        shpindexSync?.prefs?.applyStaged(reason: .foreground)
                        // Task 0218: also retries mid-backoff, so changes buffered
                        // while Shpindex was unreachable go out now.
                        shpindexSync?.appBecameActive()
                        shpindexSync?.diagnostics?.appBecameActive()
                    }
                    if phase != .active {
                        shpindexSync?.appLeftForeground()
                        shpindexSync?.diagnostics?.appLeftForeground()
                    }
                    if phase == .background {
                        // Task 0205: the footprint iOS weighs while the app is suspended.
                        ReaderMemoryMarks.record(.background)
                        // Task 0205: a book open now comes back if iOS kills the app.
                        OpenBookRestore().markOpenBookSurvived()
                        flushShpindexPushInBackground()
                        flushDiagnosticsInBackground()
                    }
                }
                .background {
                    // Supply the window default while allowing the active reader
                    // to prefer its resolved per-book appearance.
                    Color.clear.preferredColorScheme(
                        ReaderThemeV2.appColorScheme(persistedTheme: persistedReaderTheme)
                    )
                }
        }
    }

    /// Task 92 (booksync §16.5): a position or ink push still waiting on its
    /// debounce goes out now, under a background task, before iOS suspends us.
    private func flushShpindexPushInBackground() {
        guard let task = shpindexSync?.flushPendingPush(reason: ShpindexSyncCoordinator.appBackgroundReason, force: false) else { return }
        let backgroundTask = BackgroundTaskGuard(name: "Shpindex push flush")
        Task {
            await task.value
            backgroundTask.end()
        }
    }

    /// Task 0188: queued perf and log lines go out before iOS suspends us.
    private func flushDiagnosticsInBackground() {
        guard let diagnostics = shpindexSync?.diagnostics else { return }
        let backgroundTask = BackgroundTaskGuard(name: "Diagnostics upload")
        Task {
            await diagnostics.flushInBackground()
            backgroundTask.end()
        }
    }

    private var appContent: some View {
        Group {
            if let modelContainer, let contentView {
                #if DEBUG
                contentView
                    .modelContainer(modelContainer)
                    .environment(\.persistenceActor, persistenceActor)
                    .environment(\.bookImporter, bookImporterRef)
                    .modifier(TestLaunchModifier(config: testConfig))
                    .onOpenURL { [debugBridge, fileURLRouter] url in
                        // Feature #59 WI-2: Debug-bridge scheme takes
                        // priority; file URLs fall through to the router.
                        if url.scheme == DebugCommand.scheme {
                            guard let debugBridge else { return }
                            Task { @MainActor in
                                await debugBridge.handle(url)
                            }
                            return
                        }
                        fileURLRouter?.dispatch(url)
                    }
                #else
                contentView
                    .modelContainer(modelContainer)
                    .environment(\.persistenceActor, persistenceActor)
                    .environment(\.bookImporter, bookImporterRef)
                    .onOpenURL { [fileURLRouter] url in
                        // Feature #59 WI-2: Release builds only handle
                        // file:// URLs. shpindle-debug:// is not registered
                        // in Release: only the Debug configuration's
                        // Info-Debug.plist declares it.
                        fileURLRouter?.dispatch(url)
                    }
                #endif
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 48))
                        .foregroundStyle(.red)
                    Text("Unable to Open Library")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(initError ?? "An unexpected error occurred.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Unable to open library. \(initError ?? "An unexpected error occurred.")")
            }
        }
    }

    /// Returns a user-safe error message without exposing internal paths or details.
    private static func sanitizedErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        switch nsError.domain {
        case "NSCocoaErrorDomain" where nsError.code == 134_110:
            return "The library database could not be opened. It may need to be reset."
        default:
            return "The library could not be initialized. Please try restarting the app."
        }
    }

}

// MARK: - Test Launch Configuration (DEBUG only)

#if DEBUG

/// Parsed launch argument flags for UI testing.
/// Value type for safe storage in ShpindleApp.
struct TestLaunchConfig: Sendable {
    let isUITesting: Bool
    let seedEmpty: Bool
    let seedBooks: Bool
    /// `--seed-two-books` — two TXT books with real backing files for
    /// Feature #37's per-book-settings isolation test. Bug #209 / GH #804.
    let seedTwoBooks: Bool
    /// `--seed-epub-fixture` — seed the bundled `mini-epub3.epub` as a
    /// single real, openable EPUB. Bug #214 / GH #834: the `.books` seed's
    /// EPUB fixtures are metadata-only (no backing file) and never open, so
    /// the EPUB reader bottom-chrome verification test needs its own
    /// real-file seed. Implies a disk-backed store (EPUB import + selective
    /// extraction touch the filesystem).
    let seedEPUBFixture: Bool
    /// `--seed-multi-chapter-epub` (Bug #1561 / Feature #85): seed the bundled
    /// `multi-chapter-epub.epub` (4 viewport-tall chapters) as a real, openable
    /// EPUB so an XCUITest can drive a REAL cross-chapter scroll in the legacy #71
    /// continuous-stitch path. Implies a disk-backed store.
    let seedMultiChapterEPUB: Bool
    /// Task 0051: `reader-render.epub` with highlights, ink and a saved position.
    let seedReaderRender: Bool
    let seedCorruptDB: Bool
    /// `--uitesting-no-seed` — skip seeding, expect the previous launch's
    /// SwiftData store to remain. Used for terminate-then-relaunch tests
    /// (e.g. `testPositionSurvivesAppRelaunch`) where data continuity
    /// across an `app.terminate()` is the assertion. Implies
    /// disk-backed `ModelConfiguration` (bug #151 / GH #423).
    let seedKeepExisting: Bool
    /// `--reset-preferences` — wipe every UserDefaults key in
    /// `TestSeeder.knownPreferenceKeys` before the seeding step. Bug
    /// #152 (GH #426): `--uitesting` only swaps the SwiftData store
    /// for in-memory, but UserDefaults survives across
    /// `XCUIApplication.launch()` cycles, so empty-state UI tests
    /// can opt in to clearing preferences from prior simulator sessions.
    let seedResetPreferences: Bool
    /// `--reader-default-layout=<paged|scroll>` — pre-seed the EPUB layout
    /// preference into `UserDefaults` before any reader view inits its
    /// `ReaderSettingsStore`. Feature #45 WI-4c: SwiftUI segmented
    /// `Picker(.segmented)` doesn't dispatch tap-to-segment under XCUITest
    /// (gh #576), so verification tests that need paged mode pass this
    /// flag instead of driving the picker. Invalid raw values fall through
    /// to nil (no UserDefaults write; production default applies).
    let defaultEPUBLayout: EPUBLayoutPreference?
    let colorSchemeOverride: ColorScheme?
    let dynamicTypeOverride: DynamicTypeSize?
    let reduceMotion: Bool
    /// `--tts-test-mode` — feature #45 WI-4e. Swap `AVSpeechSynthesizer`
    /// for `XCUITestMockSpeechSynthesizer` at `TTSService` construction
    /// time so XCUITest verification can observe `ttsState` / `ttsOffsetUTF16`
    /// without a real audio session (which fails to activate under
    /// XCUITest headless mode on iPhone 17 Pro Simulator).
    let ttsTestMode: Bool
    /// Parses launch arguments into a typed config.
    /// Unknown flags are silently ignored.
    static func parse(_ arguments: [String]) -> TestLaunchConfig {
        let args = Set(arguments)

        let colorScheme: ColorScheme?
        if args.contains("--force-dark") {
            colorScheme = .dark
        } else if args.contains("--force-light") {
            colorScheme = .light
        } else {
            colorScheme = nil
        }

        let dynamicType: DynamicTypeSize?
        if args.contains("--dynamic-type-XS") {
            dynamicType = .xSmall
        } else if args.contains("--dynamic-type-XXXL") {
            dynamicType = .xxxLarge
        } else if args.contains("--dynamic-type-AX5") {
            dynamicType = .accessibility5
        } else {
            dynamicType = nil
        }

        // Parse --reader-default-layout=<value>. Last occurrence wins.
        // Invalid raw values fall through to nil (no override).
        var defaultEPUBLayout: EPUBLayoutPreference? = nil
        for arg in arguments where arg.hasPrefix("--reader-default-layout=") {
            let value = String(arg.dropFirst("--reader-default-layout=".count))
            if let layout = EPUBLayoutPreference(rawValue: value) {
                defaultEPUBLayout = layout
            } else {
                defaultEPUBLayout = nil
            }
        }

        return TestLaunchConfig(
            isUITesting: args.contains("--uitesting"),
            seedEmpty: args.contains("--seed-empty"),
            seedBooks: args.contains("--seed-books"),
            seedTwoBooks: args.contains("--seed-two-books"),
            seedEPUBFixture: args.contains("--seed-epub-fixture"),
            seedMultiChapterEPUB: args.contains("--seed-multi-chapter-epub"),
            seedReaderRender: args.contains("--seed-reader-render"),
            seedCorruptDB: args.contains("--seed-corrupt-db"),
            seedKeepExisting: args.contains("--uitesting-no-seed"),
            seedResetPreferences: args.contains("--reset-preferences"),
            defaultEPUBLayout: defaultEPUBLayout,
            colorSchemeOverride: colorScheme,
            dynamicTypeOverride: dynamicType,
            reduceMotion: args.contains("--reduce-motion"),
            ttsTestMode: args.contains("--tts-test-mode")
        )
    }

    /// A no-op config for non-test launches.
    static let none = TestLaunchConfig(
        isUITesting: false,
        seedEmpty: false,
        seedBooks: false,
        seedTwoBooks: false,
        seedEPUBFixture: false,
        seedMultiChapterEPUB: false,
        seedReaderRender: false,
        seedCorruptDB: false,
        seedKeepExisting: false,
        seedResetPreferences: false,
        defaultEPUBLayout: nil,
        colorSchemeOverride: nil,
        dynamicTypeOverride: nil,
        reduceMotion: false,
        ttsTestMode: false
    )
}

/// Applies test launch overrides as SwiftUI modifiers.
struct TestLaunchModifier: ViewModifier {
    let config: TestLaunchConfig

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(config.colorSchemeOverride)
            .ifLet(config.dynamicTypeOverride) { view, size in
                view.dynamicTypeSize(size)
            }
            .transaction { transaction in
                if config.reduceMotion {
                    transaction.animation = nil
                }
            }
    }
}

/// Conditional modifier helper for optional values.
private extension View {
    @ViewBuilder
    func ifLet<T, Modified: View>(
        _ value: T?,
        @ViewBuilder transform: (Self, T) -> Modified
    ) -> some View {
        if let value {
            transform(self, value)
        } else {
            self
        }
    }
}

#endif
