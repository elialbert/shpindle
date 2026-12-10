// Purpose: Honours Shpindex device-library intents on this phone (task 0107,
// sync-protocol.md §21): after the ordinary sync on launch and foreground, pull
// the desired state, download pinned books, remove the files of evicted books,
// and report what the phone holds.
//
// Key decisions:
// - Runs only after a successful sync cycle (§21.6 step 1), at most one pass at a
//   time, and only when the server advertises `device_library_management`. The
//   device advertises its own support with its first self-report (§21.5).
// - A pass refuses to act when the desired snapshot's epoch or tenant differs from
//   the last completed sync: §9 recovery must run first.
// - Eviction keeps every row: the Book becomes `.remoteOnly` and only its file is
//   removed (§21.1). Open books, unacknowledged local changes and local copies
//   that differ from the server's EPUB are skipped with the §21.5 reason codes.
// - A failed download is reported and backs off per (book, revision); a pass never
//   retries a book itself.
// - Manual actions (§21.2): a pinned book deleted on the phone, or a book downloaded
//   from the Shpindex sheet, queues an `evicted`/`pinned` intent with its op_id in
//   the state file; it is POSTed after registration and before reconciling.
// - A 410 `deviceGone` backs off (1h doubling to 24h) instead of retrying every foreground.
// - Requests go through the coordinator's library session, so sign-out, a
//   rejected token and server Retry-After all apply.
//
// @coordinates-with: ShpindexDeviceLibraryState.swift, ShpindexDeviceLibraryWire.swift,
//   PersistenceActor+ShpindexDeviceLibrary.swift, ShpindexSyncCoordinator.swift,
//   ShpindexLibraryClient+Download.swift

import Foundation
import OSLog

enum ShpindexDeviceLibraryError: Error, Equatable {
    /// The library context's epoch or tenant changed (`410 cursor_expired`).
    case contextExpired
    /// The desired state kept changing while it was paged (`409 library_changed`).
    case libraryChanged
    /// This device cannot report (`403`/`404` on the report route).
    case reportingRefused
    /// `410 gone`: the server revoked this device.
    case deviceGone
    case invalidResponse
}

@MainActor
final class ShpindexDeviceLibrary {
    static let feature = "device_library_management"
    static let reportBatchSize = 100
    static let pageLimit = 500
    static let maxPages = 200
    static let maxSnapshotAttempts = 3
    /// File operations between two `since_rev` refreshes (§21.6 step 4).
    static let fileBatchSize = 5
    /// Free space kept beyond a download's size.
    static let spaceMargin: Int64 = 50 * 1024 * 1024
    /// Largest EPUB a pin downloads; also bounds the bytes accepted for one file.
    static let maxDownloadBytes: Int64 = 1024 * 1024 * 1024
    static let logger = Logger(subsystem: "com.elialbert.shpindle", category: "DeviceLibrary")

    private weak var sync: ShpindexSyncCoordinator?
    let store: PersistenceActor
    let importer: any BookImporting
    let stateRoot: URL?
    let cacheRoot: URL?
    let isBookOpen: @MainActor (String) -> Bool
    let now: @MainActor () -> Date
    let availableSpace: @MainActor () -> Int64?

    /// The pass in progress; manual actions made meanwhile go into its state so its saves keep them.
    private var activePass: ShpindexDeviceLibraryPass?
    /// What starts work after a manual action; nil routes through the ordinary sync (tests override).
    var manualActionTrigger: (@MainActor () -> Void)?
    private var running: Task<Void, Never>?
    private var runID = UUID()
    private var rerun = false
    private var featureCache: (session: UUID, supported: Bool)?

    init(
        sync: ShpindexSyncCoordinator,
        store: PersistenceActor,
        importer: any BookImporting,
        stateRoot: URL? = nil,
        cacheRoot: URL? = nil,
        isBookOpen: @escaping @MainActor (String) -> Bool = { ReaderOpenBooks.isOpen($0) },
        now: @escaping @MainActor () -> Date = { Date() },
        availableSpace: @escaping @MainActor () -> Int64? = { ShpindexDeviceLibrary.deviceAvailableSpace() }
    ) {
        self.sync = sync
        self.store = store
        self.importer = importer
        self.stateRoot = stateRoot
        self.cacheRoot = cacheRoot
        self.isBookOpen = isBookOpen
        self.now = now
        self.availableSpace = availableSpace
    }

    var isRunning: Bool { running != nil }

    /// Starts a pass, or queues one more after the pass in progress.
    @discardableResult
    func requestReconcile() -> Task<Void, Never>? {
        if let running {
            rerun = true
            return running
        }
        let id = UUID()
        runID = id
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                rerun = false
                await reconcile()
            } while rerun && !Task.isCancelled
            if runID == id { running = nil }
        }
        running = task
        return task
    }

    /// Sign-out or a rejected token: stops the pass in progress.
    func cancel() {
        rerun = false
        running?.cancel()
        running = nil
        runID = UUID()
        featureCache = nil
    }

    /// One reconciliation pass. Errors end the pass; state stays for the next one.
    func reconcile() async {
        guard let sync, let account = sync.libraryAccount else { return }
        let stateStore: ShpindexDeviceLibraryStateStore
        do {
            stateStore = try ShpindexDeviceLibraryStateStore(
                accountKey: account.tokenKey, deviceID: account.deviceID, root: stateRoot
            )
        } catch {
            Self.logger.error("Device library: could not open its state file")
            return
        }
        let pass = ShpindexDeviceLibraryPass(
            library: self, sync: sync, client: ShpindexLibraryClient(sync: sync, cacheRoot: cacheRoot),
            deviceID: account.deviceID.lowercased(), stateStore: stateStore
        )
        if pass.isBackingOffGone {
            Self.logger.notice("Device library: backing off after 410 gone")
            return
        }
        activePass = pass
        defer { activePass = nil }
        do {
            guard try await serverSupportsLibrary(sync: sync, session: pass.client.session) else { return }
            try await pass.run()
        } catch {
            pass.logStop(error)
        }
    }

    // MARK: - Manual intents (§21.2)

    /// A manual download records `pinned`; sent on the next pass (started here).
    func recordManualPin(bookID: UUID) {
        queueManualIntent(bookID: bookID.uuidString.lowercased(), state: .pinned, skipIfAlreadyEvicted: false)
    }

    /// The user deleted this local book: if the server pins it, record `evicted` so it is not
    /// downloaded again. Call before the local rows are removed.
    func recordLocalDelete(fingerprintKey: String) async {
        guard let ids = try? await store.shpindexBookIDs(fingerprintKey: fingerprintKey) else { return }
        for id in ids { queueManualIntent(bookID: id, state: .evicted, skipIfAlreadyEvicted: true) }
    }

    private func queueManualIntent(bookID: String, state desired: ShpindexDesiredState, skipIfAlreadyEvicted: Bool) {
        do {
            if let activePass {
                if skipIfAlreadyEvicted, Self.alreadyEvicted(activePass.state, bookID) { return }
                try activePass.queueManualIntent(bookID: bookID, state: desired)
            } else {
                guard let sync, let account = sync.libraryAccount else { return }
                let stateStore = try ShpindexDeviceLibraryStateStore(
                    accountKey: account.tokenKey, deviceID: account.deviceID, root: stateRoot
                )
                var state = stateStore.load()
                if skipIfAlreadyEvicted, Self.alreadyEvicted(state, bookID) { return }
                state.queueManualIntent(bookID: bookID, state: desired, now: now())
                try stateStore.save(state)
            }
            if let manualActionTrigger {
                manualActionTrigger()
            } else if let sync, sync.libraryAccount != nil {
                // §21.6 step 1: the ordinary sync runs first, then the pass.
                sync.requestSync(reconcileLibrary: true)
            } else {
                requestReconcile()
            }
        } catch {
            Self.logger.error("Device library: could not save a manual intent")
        }
    }

    /// Nothing to tell the server when it already holds `evicted` and no newer pin is waiting.
    private static func alreadyEvicted(_ state: ShpindexDeviceLibraryState, _ bookID: String) -> Bool {
        state.intents[bookID]?.state == .evicted && !state.hasQueuedPin(bookID)
    }

    private func serverSupportsLibrary(sync: ShpindexSyncCoordinator, session: UUID) async throws -> Bool {
        if let featureCache, featureCache.session == session { return featureCache.supported }
        struct Info: Decodable { let features: [String]? }
        let response = try await sync.readLibrary(session: session, path: "/v1/server")
        guard response.statusCode == 200 else { throw response.failure(message: "") }
        guard let info = try? JSONDecoder().decode(Info.self, from: response.body) else {
            throw ShpindexDeviceLibraryError.invalidResponse
        }
        let supported = info.features?.contains(Self.feature) ?? false
        featureCache = (session, supported)
        if !supported { Self.logger.notice("Device library: server does not offer device library management") }
        return supported
    }

    nonisolated static func deviceAvailableSpace() -> Int64? {
        let home = URL(filePath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
