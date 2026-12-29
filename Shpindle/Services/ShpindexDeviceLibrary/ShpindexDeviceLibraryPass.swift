// Purpose: One device-library reconciliation pass (task 0107, sync-protocol.md
// §21.6 steps 2–7). See ShpindexDeviceLibrary.swift for the policy summary.
//
// Order: resend the report outbox; read the full desired snapshot; register the
// capability; report baseline holdings; evict; download pins in small batches,
// refreshing with `since_rev` around each batch.

import Foundation
import OSLog

@MainActor
final class ShpindexDeviceLibraryPass {
    /// What the phone observed for one book, before it gets an op id and sequence.
    struct Observation: Equatable {
        let bookID: String
        let present: Bool
        let sha256: String?
        let desiredRev: Int64
        let outcome: ShpindexReportOutcome
        let reason: ShpindexReportReason?

        static func observed(_ id: String, rev: Int64, present sha: String?) -> Self {
            .init(bookID: id, present: sha != nil, sha256: sha, desiredRev: rev, outcome: .observed, reason: nil)
        }

        static func failed(_ id: String, rev: Int64, _ reason: ShpindexReportReason, present sha: String?) -> Self {
            .init(bookID: id, present: sha != nil, sha256: sha, desiredRev: rev, outcome: .failed, reason: reason)
        }

        static func skipped(_ id: String, rev: Int64, _ reason: ShpindexReportReason, present sha: String?) -> Self {
            .init(bookID: id, present: sha != nil, sha256: sha, desiredRev: rev, outcome: .skipped, reason: reason)
        }
    }

    private struct DesiredRead {
        let context: ShpindexLibraryContext
        let headRev: Int64
        let intents: [String: ShpindexDesiredIntent]
    }

    private struct Fetched {
        let bookID: String
        let rev: Int64
        let book: ShpindexLibraryBook
        let file: URL
    }

    private struct Tally {
        var downloaded = 0, evicted = 0, failed = 0, skipped = 0, reported = 0
    }

    private unowned let library: ShpindexDeviceLibrary
    private let sync: ShpindexSyncCoordinator
    let client: ShpindexLibraryClient
    private let deviceID: String
    private let stateStore: ShpindexDeviceLibraryStateStore
    private(set) var state: ShpindexDeviceLibraryState
    private var tally = Tally()
    private var logger: TailLogger { ShpindexDeviceLibrary.logger }

    init(
        library: ShpindexDeviceLibrary, sync: ShpindexSyncCoordinator, client: ShpindexLibraryClient,
        deviceID: String, stateStore: ShpindexDeviceLibraryStateStore
    ) {
        self.library = library
        self.sync = sync
        self.client = client
        self.deviceID = deviceID
        self.stateStore = stateStore
        state = stateStore.load()
    }

    private var path: String { "/v1/devices/\(deviceID)/library" }

    // MARK: - Pass

    func run() async throws {
        let ink = try await library.store.fetchInkSyncState()
        guard let epoch = ink.syncEpoch, !epoch.isEmpty, let tenant = ink.tenantId, !tenant.isEmpty else {
            logger.notice("Device library: waiting for a completed sync")
            return
        }
        let syncContext = ShpindexLibraryContext(epoch: epoch, tenantID: tenant.lowercased())

        // Old-epoch ops are dropped here, not resent with a new epoch (§21.6 step 2).
        try await flushOutbox(dropExpired: true)

        let snapshot = try await readDesired(since: nil)
        guard snapshot.context == syncContext else {
            // §21.6 step 1: §9 recovery runs first; act on the next pass.
            logger.notice("Device library: library context differs from the last sync; waiting for sync recovery")
            return
        }
        state.adoptSnapshot(context: snapshot.context, headRev: snapshot.headRev, intents: snapshot.intents)
        try save()
        let pinned = state.intents.values.filter { $0.state == .pinned }.count
        let evicted = state.intents.values.filter { $0.state == .evicted }.count
        logger.notice("Device library: fetched \(snapshot.intents.count, privacy: .public) intents (pinned \(pinned, privacy: .public), evicted \(evicted, privacy: .public)), head \(snapshot.headRev, privacy: .public)")

        if state.registeredContext != syncContext {
            try await post([], context: syncContext)
            state.registeredContext = syncContext
            try save()
            logger.notice("Device library: registered device library support")
        }

        // §21.2: manual actions go out before remote intents are reconciled, so they win.
        if try await flushManualIntents() { try await refresh() }

        let plan = try await baseline()
        try await flushOutbox()
        try await evict(plan.evictions)
        try await download(plan.pins)
        if state.goneBackoff != nil {
            state.goneBackoff = nil
            try save()
        }
        logger.notice("Device library: pass done: downloaded \(self.tally.downloaded, privacy: .public), evicted \(self.tally.evicted, privacy: .public), failed \(self.tally.failed, privacy: .public), skipped \(self.tally.skipped, privacy: .public), reported \(self.tally.reported, privacy: .public)")
    }

    /// True while a `410 gone` backoff holds passes off the network.
    var isBackingOffGone: Bool { state.isGoneBackingOff(now: library.now()) }

    /// Queues a manual action (§21.2), saved before the caller changes anything locally.
    func queueManualIntent(bookID: String, state desired: ShpindexDesiredState) throws {
        state.queueManualIntent(bookID: bookID, state: desired, now: library.now())
        try save()
    }

    func logStop(_ error: Error) {
        if error is CancellationError || (error as? ShpindexLibraryError) == .notSignedIn {
            logger.notice("Device library: pass stopped (signed out or cancelled)")
        } else if (error as? ShpindexDeviceLibraryError) == .contextExpired {
            logger.notice("Device library: epoch or tenant changed; waiting for sync recovery")
        } else if (error as? ShpindexDeviceLibraryError) == .deviceGone {
            // Revoked: stop retrying on every foreground; back off until it has had time to change.
            state.recordGone(now: library.now())
            try? save()
            logger.error("Device library: server says this device is gone; backing off until \(self.state.goneBackoff?.retryAt.description ?? "later", privacy: .public)")
        } else {
            logger.error("Device library: pass stopped: \(Self.describe(error), privacy: .public)")
        }
    }

    // MARK: - Baseline (§21.5, §21.6 step 3)

    private func baseline() async throws -> (evictions: [ShpindexDeviceLibraryHolding], pins: [String]) {
        let holdings = try await library.store.shpindexDeviceLibraryHoldings()
        let present = holdings.filter { $0.value.isPresent }
        var ids = Set(present.keys).union(state.reportedPresent)
        ids.formUnion(state.intents.filter { $0.value.state != nil }.keys)
        let now = library.now()
        var observations: [Observation] = []
        var evictions: [ShpindexDeviceLibraryHolding] = []
        var pins: [String] = []
        for id in ids.sorted() {
            let intent = state.intents[id]
            let rev = intent?.rev ?? 0
            let held = present[id]
            let sha = held?.serverSHA256?.lowercased()
            switch intent?.state {
            case .pinned:
                if intent?.removed == true {
                    observations.append(.failed(id, rev: rev, .bookRemoved, present: sha))
                } else if held != nil {
                    observations.append(.observed(id, rev: rev, present: sha))
                } else if !state.isBackingOff(id, rev: rev, now: now) {
                    pins.append(id)
                }
                // In backoff: the last failure report stands until the retry.
            case .evicted:
                if let held {
                    evictions.append(held)
                } else if let local = holdings[id], local.hasLocalFile {
                    // A local file that is not the server's EPUB: removing it could lose the only copy.
                    observations.append(.skipped(id, rev: rev, .localOnly, present: nil))
                } else {
                    observations.append(.observed(id, rev: rev, present: nil))
                }
            case nil:
                if held != nil || state.reportedPresent.contains(id) {
                    observations.append(.observed(id, rev: rev, present: sha))
                }
            }
        }
        try enqueue(observations)
        return (evictions, pins)
    }

    // MARK: - Evict (§21.6 step 6)

    private func evict(_ holdings: [ShpindexDeviceLibraryHolding]) async throws {
        guard !holdings.isEmpty else { return }
        try await refresh()
        for holding in holdings {
            guard let intent = state.intents[holding.bookID], intent.state == .evicted else { continue }
            // The user pinned it again while this pass ran (§21.6): the file stays.
            guard !state.hasQueuedPin(holding.bookID) else { continue }
            let observation = try await evict(holding, rev: intent.rev)
            try enqueue([observation])
        }
        try await flushOutbox()
    }

    private func evict(_ holding: ShpindexDeviceLibraryHolding, rev: Int64) async throws -> Observation {
        let id = holding.bookID
        let key = holding.fingerprintKey
        // Every report says what the phone actually holds now (§21.5: actual presence).
        let sha = holding.isPresent ? holding.serverSHA256?.lowercased() : nil
        if sha == nil {
            return holding.hasLocalFile
                ? .skipped(id, rev: rev, .localOnly, present: nil)
                : .observed(id, rev: rev, present: nil)
        }
        if library.isBookOpen(key) {
            logger.notice("Device library: evict \(id, privacy: .public) deferred, book is open")
            return .skipped(id, rev: rev, .bookInUse, present: sha)
        }
        if try await library.store.shpindexBookHasUnsyncedData(bookID: id, fingerprintKey: key) {
            logger.notice("Device library: evict \(id, privacy: .public) skipped, unsynced changes")
            return .skipped(id, rev: rev, .unsyncedData, present: sha)
        }
        // The unsynced-data check suspended: a pin queued meanwhile must stop the removal.
        if state.hasQueuedPin(id) { return .observed(id, rev: rev, present: sha) }
        try client.checkSession()
        try await library.store.setBookFileState(fingerprintKey: key, newState: .remoteOnly)
        // Same again after the file-state write, before anything is removed.
        if state.hasQueuedPin(id) {
            try await library.store.setBookFileState(fingerprintKey: key, newState: .local)
            return .observed(id, rev: rev, present: sha)
        }
        // No suspension between this check and the removal: a reader cannot open in between.
        if library.isBookOpen(key) {
            try await library.store.setBookFileState(fingerprintKey: key, newState: .local)
            return .skipped(id, rev: rev, .bookInUse, present: sha)
        }
        do {
            try FileManager.default.removeItem(at: holding.fileURL)
        } catch {
            if FileManager.default.fileExists(atPath: holding.fileURL.path) {
                try await library.store.setBookFileState(fingerprintKey: key, newState: .local)
                logger.error("Device library: evict \(id, privacy: .public) failed: io_error")
                return .failed(id, rev: rev, .ioError, present: sha)
            }
        }
        // Disposable cache only (§21.1): the reader's open snapshot of this book.
        OpenSnapshotStore.shared.remove(book: key)
        // The library list refreshes on this; the uploader ignores it without a key.
        NotificationCenter.default.post(name: .bookDidImport, object: nil)
        logger.notice("Device library: evicted \(id, privacy: .public)")
        return .init(bookID: id, present: false, sha256: nil, desiredRev: rev, outcome: .evicted, reason: nil)
    }

    // MARK: - Pin (§21.6 step 5)

    private func download(_ ids: [String]) async throws {
        var remaining = ids[...]
        while !remaining.isEmpty {
            let batch = remaining.prefix(ShpindexDeviceLibrary.fileBatchSize)
            remaining = remaining.dropFirst(batch.count)
            try await refresh()
            var fetched: [Fetched] = []
            var observations: [Observation] = []
            for id in batch {
                guard let intent = state.intents[id], intent.state == .pinned else { continue }
                // The user deleted this book while the pass ran: do not bring it back.
                guard !state.hasQueuedEviction(id) else { continue }
                if intent.removed {
                    observations.append(.failed(id, rev: intent.rev, .bookRemoved, present: nil))
                    continue
                }
                switch try await fetch(id, rev: intent.rev) {
                case .success(let item): fetched.append(item)
                case .failure(let observation): observations.append(observation)
                }
            }
            if !fetched.isEmpty { try await refresh() }
            for item in fetched {
                observations.append(try await install(item))
            }
            try enqueue(observations)
            try await flushOutbox()
        }
    }

    private enum FetchResult {
        case success(Fetched)
        case failure(Observation)
    }

    private func fetch(_ id: String, rev: Int64) async throws -> FetchResult {
        do {
            guard let uuid = UUID(uuidString: id), let book = try await client.book(id: uuid),
                  let file = book.file, file.validatedFingerprint != nil else {
                return .failure(fail(id, rev: rev, .fileUnavailable))
            }
            // Untrusted server JSON: the record must be the book that was asked for, and a pinned one.
            guard book.bookID == id, state.intents[book.bookID]?.state == .pinned else {
                return .failure(fail(id, rev: rev, .fileUnavailable))
            }
            guard file.size <= ShpindexDeviceLibrary.maxDownloadBytes else {
                return .failure(fail(id, rev: rev, .fileUnavailable))
            }
            // Fail closed: unknown free space counts as too little.
            guard let space = library.availableSpace(), space >= file.size + ShpindexDeviceLibrary.spaceMargin else {
                return .failure(fail(id, rev: rev, .storageFull))
            }
            let url = try await client.download(book) { _ in }
            return .success(Fetched(bookID: id, rev: rev, book: book, file: url))
        } catch {
            guard let reason = Self.reason(for: error) else { throw error }
            return .failure(fail(id, rev: rev, reason))
        }
    }

    private func install(_ item: Fetched) async throws -> Observation {
        defer {
            do { try client.removeIfPresent(item.file) } catch {
                logger.error("Device library: could not remove a downloaded temporary file")
            }
        }
        guard item.book.bookID == item.bookID else {
            return fail(item.bookID, rev: item.rev, .fileUnavailable)
        }
        guard let intent = state.intents[item.bookID], intent.state == .pinned, !intent.removed,
              !state.hasQueuedEviction(item.bookID) else {
            logger.notice("Device library: download of \(item.bookID, privacy: .public) discarded, intent changed")
            tally.skipped += 1
            return .skipped(item.bookID, rev: item.rev, .intentChanged, present: nil)
        }
        let diskSHA: String
        do {
            try client.checkSession()
            _ = try await library.importer.importFile(at: item.file, source: .shpindex, titleOverride: item.book.title)
            let locals = try await library.store.fetchAllLibraryBooks()
            guard let local = item.book.localCopy(in: locals) else { throw ShpindexLibraryError.importFailed }
            // Task 0122: the link and the report carry the hash of the file on disk, not the list record's.
            diskSHA = try await client.linkImported(item.book, to: local, store: library.store)
        } catch {
            guard let reason = Self.reason(for: error) else { throw error }
            return fail(item.bookID, rev: item.rev, reason)
        }
        state.failures[item.bookID] = nil
        tally.downloaded += 1
        logger.notice("Device library: downloaded \(item.bookID, privacy: .public)")
        return .init(
            bookID: item.bookID, present: true, sha256: diskSHA.lowercased(),
            desiredRev: item.rev, outcome: .downloaded, reason: nil
        )
    }

    private func fail(_ id: String, rev: Int64, _ reason: ShpindexReportReason) -> Observation {
        state.recordFailure(id, rev: rev, now: library.now())
        logger.error("Device library: download of \(id, privacy: .public) failed: \(reason.rawValue, privacy: .public)")
        return .failed(id, rev: rev, reason, present: nil)
    }

    /// The §21.5 reason for a failed download, or nil when the pass itself must stop.
    static func reason(for error: Error) -> ShpindexReportReason? {
        switch error {
        case is CancellationError:
            return nil
        case let error as ShpindexLibraryError:
            switch error {
            case .notSignedIn: return nil
            case .checksumMismatch: return .checksumMismatch
            case .invalidBook: return .fileUnavailable
            case .incompleteDownload: return .networkError
            case .importFailed: return .ioError
            }
        case let error as ShpindexSyncError:
            switch error {
            case .unauthorized: return nil
            case .httpError(let status, _) where status == 404 || status == 410: return .fileUnavailable
            default: return .networkError
            }
        case is ShpindexAccountError, is URLError:
            return .networkError
        case let error as CocoaError where error.code == .fileWriteOutOfSpace:
            return .storageFull
        default:
            let error = error as NSError
            return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC) ? .storageFull : .ioError
        }
    }

    // MARK: - Desired state (§21.4)

    /// Merges a `since_rev` delta (§21.6 step 4).
    private func refresh() async throws {
        guard let context = state.context else { return }
        let delta = try await readDesired(since: state.headRev)
        guard delta.context == context else { throw ShpindexDeviceLibraryError.contextExpired }
        state.mergeDelta(headRev: delta.headRev, intents: delta.intents)
        try save()
        if !delta.intents.isEmpty {
            logger.notice("Device library: fetched \(delta.intents.count, privacy: .public) changed intents, head \(self.state.headRev, privacy: .public)")
        }
    }

    /// Reads every page; restarts when the library changes mid-traversal.
    private func readDesired(since: Int64?) async throws -> DesiredRead {
        for attempt in 1...ShpindexDeviceLibrary.maxSnapshotAttempts {
            do {
                return try await readDesiredPages(since: since)
            } catch ShpindexDeviceLibraryError.libraryChanged where attempt < ShpindexDeviceLibrary.maxSnapshotAttempts {
                logger.notice("Device library: library changed while paging; restarting")
            }
        }
        throw ShpindexDeviceLibraryError.libraryChanged
    }

    private func readDesiredPages(since: Int64?) async throws -> DesiredRead {
        var token: String?
        var first: ShpindexDesiredPage?
        var intents: [String: ShpindexDesiredIntent] = [:]
        for _ in 0..<ShpindexDeviceLibrary.maxPages {
            var query = [URLQueryItem(name: "limit", value: String(ShpindexDeviceLibrary.pageLimit))]
            if let since { query.append(URLQueryItem(name: "since_rev", value: String(since))) }
            if let token { query.append(URLQueryItem(name: "page_token", value: token)) }
            let response = try await sync.readLibrary(session: client.session, path: path + "/desired", query: query)
            switch response.statusCode {
            case 200: break
            case 409: throw ShpindexDeviceLibraryError.libraryChanged
            case 410: throw Self.goneError(response)
            default: throw response.failure(message: "")
            }
            guard let page = try? JSONDecoder().decode(ShpindexDesiredPage.self, from: response.body),
                  page.deviceID.lowercased() == deviceID else {
                throw ShpindexDeviceLibraryError.invalidResponse
            }
            if let first, first.epoch != page.epoch || first.tenantID != page.tenantID || first.headRev != page.headRev {
                throw ShpindexDeviceLibraryError.libraryChanged
            }
            first = first ?? page
            for item in page.items { intents[item.bookID] = item.intent }
            guard let next = page.nextPageToken, next != token else {
                return DesiredRead(
                    context: .init(epoch: page.epoch, tenantID: page.tenantID.lowercased()),
                    headRev: page.headRev, intents: intents
                )
            }
            token = next
        }
        throw ShpindexDeviceLibraryError.invalidResponse
    }

    // MARK: - Reports (§21.5, §21.6 step 7)

    /// Gives each observation its op id and sequence and persists it before sending.
    private func enqueue(_ observations: [Observation]) throws {
        guard !observations.isEmpty, let context = state.context else { return }
        let now = library.now()
        for observation in observations {
            let item = ShpindexReportItem(
                opID: UUID(), bookID: observation.bookID,
                observationSeq: state.nextObservationSeq(now: now),
                present: observation.present, fileSHA256: observation.present ? observation.sha256 : nil,
                desiredRev: observation.desiredRev, outcome: observation.outcome, reason: observation.reason
            )
            // A newer observation supersedes an unsent one for the same book; a batch
            // may name a book once (§21.4), and the older one need never land.
            state.outbox.removeAll { $0.item.bookID == observation.bookID }
            state.outbox.append(.init(context: context, item: item))
            if observation.present {
                state.reportedPresent.insert(observation.bookID)
            } else {
                state.reportedPresent.remove(observation.bookID)
            }
            switch observation.outcome {
            case .failed: tally.failed += 1
            case .skipped where observation.reason != .intentChanged: tally.skipped += 1
            case .evicted: tally.evicted += 1
            default: break
            }
        }
        try save()
    }

    /// The oldest run of same-context items, at most one per book and at most a batch.
    static func nextBatch(
        _ outbox: [ShpindexDeviceLibraryState.PendingReport], context: ShpindexLibraryContext
    ) -> [ShpindexDeviceLibraryState.PendingReport] {
        var books = Set<String>()
        var batch: [ShpindexDeviceLibraryState.PendingReport] = []
        for entry in outbox {
            guard entry.context == context, batch.count < ShpindexDeviceLibrary.reportBatchSize else { break }
            if books.insert(entry.item.bookID).inserted { batch.append(entry) }
        }
        return batch
    }

    /// Sends the outbox in batches, oldest first, each with its original op id and context.
    /// `dropExpired`: an epoch or tenant change drops those ops and goes on, instead of
    /// ending the pass (used before the pass reads a fresh snapshot).
    private func flushOutbox(dropExpired: Bool = false) async throws {
        while let context = state.outbox.first?.context {
            let batch = Self.nextBatch(state.outbox, context: context)
            let sent = Set(batch.map(\.item.opID))
            do {
                try await post(batch.map(\.item), context: context)
            } catch ShpindexDeviceLibraryError.contextExpired {
                // §21.6 step 2: drop old-context ops; inventory is reported afresh.
                state.outbox.removeAll { $0.context == context }
                try save()
                logger.notice("Device library: dropped \(batch.count, privacy: .public) reports from an old epoch")
                if !dropExpired { throw ShpindexDeviceLibraryError.contextExpired }
                continue
            } catch ShpindexDeviceLibraryError.invalidResponse {
                // A whole-request validation failure would repeat forever: drop the batch.
                state.outbox.removeAll { sent.contains($0.item.opID) }
                try save()
                logger.error("Device library: server rejected a report batch; dropped \(batch.count, privacy: .public)")
                continue
            }
            state.outbox.removeAll { sent.contains($0.item.opID) }
            try save()
        }
    }

    // MARK: - Manual intents (§21.2, §21.4)

    /// Sends queued manual pin/evict actions. Returns true when the server was told something.
    private func flushManualIntents() async throws -> Bool {
        guard let current = state.context else { return false }
        // A manual action made in an older context is dropped, never replayed into this one.
        let before = state.manualIntents.count
        state.manualIntents.removeAll { $0.context != nil && $0.context != current }
        let droppedStale = state.dropStaleManualIntents(now: library.now())
        if state.manualIntents.count != before || droppedStale { try save() }
        var sentAny = false
        while !state.manualIntents.isEmpty {
            // §21.6 step 1: a manual action made during this pass waits for the sync it triggered.
            // Checked before every batch: one may be queued while a POST is in flight.
            guard !library.manualIntentsAwaitSync else {
                logger.notice("Device library: manual intents wait for the next successful sync")
                break
            }
            var bound = false
            for index in state.manualIntents.indices where state.manualIntents[index].context == nil {
                state.manualIntents[index].context = current
                bound = true
            }
            // The binding is durable before the POST, so a crash mid-send resends into the same context.
            if bound { try save() }
            let batch = Array(state.manualIntents.prefix(ShpindexDeviceLibrary.reportBatchSize))
            let sent = Set(batch.map(\.opID))
            let items = batch.map { entry in
                ["op_id": entry.opID.uuidString.lowercased(), "book_id": entry.bookID, "desired_state": entry.state.rawValue]
            }
            let body = try JSONSerialization.data(withJSONObject: [
                "epoch": current.epoch, "tenant_id": current.tenantID, "items": items
            ] as [String: Any])
            let response = try await sync.sendLibrary(
                session: client.session, method: "POST", path: path + "/desired",
                headers: ["Content-Type": "application/json"], body: body
            )
            switch response.statusCode {
            case 200:
                sentAny = true
            case 410:
                let error = Self.goneError(response)
                if error == .contextExpired {
                    state.manualIntents.removeAll { sent.contains($0.opID) }
                    try save()
                }
                throw error
            case 400, 413, 422:
                // Would repeat forever: drop the batch.
                logger.error("Device library: server rejected manual intents; dropped \(batch.count, privacy: .public)")
            case 403, 404:
                throw ShpindexDeviceLibraryError.reportingRefused
            default:
                throw response.failure(message: "")
            }
            state.manualIntents.removeAll { sent.contains($0.opID) }
            try save()
        }
        if sentAny { logger.notice("Device library: sent manual intents") }
        return sentAny
    }

    private func post(_ items: [ShpindexReportItem], context: ShpindexLibraryContext) async throws {
        let body = try JSONEncoder().encode(ShpindexReportRequest(epoch: context.epoch, tenantID: context.tenantID, items: items))
        let response = try await sync.sendLibrary(
            session: client.session, method: "POST", path: path + "/report",
            headers: ["Content-Type": "application/json"], body: body
        )
        switch response.statusCode {
        case 200: break
        case 410: throw Self.goneError(response)
        case 403, 404:
            logger.error("Device library: server refused reports from this device (\(response.statusCode, privacy: .public))")
            throw ShpindexDeviceLibraryError.reportingRefused
        case 400, 413, 422: throw ShpindexDeviceLibraryError.invalidResponse
        default: throw response.failure(message: "")
        }
        guard !items.isEmpty else { return }
        guard let decoded = try? JSONDecoder().decode(ShpindexReportResponse.self, from: response.body) else {
            // The server applied the batch; a lost body only costs the per-item tally.
            logger.error("Device library: could not read the report response")
            return
        }
        var counts: [String: Int] = [:]
        for result in decoded.results {
            counts[result.status, default: 0] += 1
            if result.status == "conflict", let seq = result.observationSeq {
                // The server holds a newer observation; never send a lower sequence again.
                state.lastObservationSeq = max(state.lastObservationSeq, seq)
            } else if result.status == "rejected" {
                logger.error("Device library: report rejected: \(result.error?.errorCode ?? "unknown", privacy: .public)")
            }
        }
        tally.reported += items.count
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        logger.notice("Device library: reported \(items.count, privacy: .public) (\(summary, privacy: .public))")
    }

    static let contextReasons: Set<String> = ["epoch_changed", "tenant_changed", "tenant_and_epoch_changed"]

    /// §21.8: `410 cursor_expired` with an epoch/tenant reason is a context change; any
    /// other 410 (`gone`: this device was revoked) ends the pass and keeps the outbox.
    static func goneError(_ response: ShpindexHTTPResponse) -> ShpindexDeviceLibraryError {
        let problem = try? JSONDecoder().decode(ShpindexProblemBody.self, from: response.body)
        guard problem?.errorCode == "cursor_expired", let reason = problem?.reason,
              contextReasons.contains(reason) else { return .deviceGone }
        return .contextExpired
    }

    private func save() throws {
        try stateStore.save(state)
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let error as ShpindexDeviceLibraryError: "\(error)"
        case let error as ShpindexSyncError:
            if case .httpError(let status, _) = error { "http \(status)" } else { "\(error)" }
        case let error as URLError: "network \(error.code.rawValue)"
        default: String(describing: type(of: error))
        }
    }
}
