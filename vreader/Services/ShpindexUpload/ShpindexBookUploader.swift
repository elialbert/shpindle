// Purpose: Background uploader for phone-imported books (task 0029). Queues
// imports and a one-time backfill per account, uploads them one at a time with
// `ShpindexBookUpload`, links each to its server book id with 0025's linking,
// and retries transient failures with capped exponential backoff and jitter.
//
// Key decisions:
// - Every request goes through `ShpindexSyncCoordinator.sendLibrary`, which adds
//   the token only for the signed-in account's own server and fails once the
//   library session changes (sign-out, re-login, account switch).
// - The queue is stored per account; the worker only reads the queue of the
//   account it started for, so queued work never moves to another account.
// - Queue state is never held across an `await`: each change reloads, edits and
//   saves the file in one main-actor step.
//
// @coordinates-with: ShpindexSyncCoordinator.swift, ShpindexBookUpload.swift,
//   ShpindexUploadQueue.swift, PersistenceActor+ShpindexUpload.swift

import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class ShpindexBookUploader {
    typealias Wait = @Sendable (Duration) async throws -> Void
    typealias FileLocator = (_ fingerprintKey: String, _ format: String) -> URL

    /// Books queued for the signed-in account that have not failed for good.
    private(set) var pendingCount = 0
    /// Books the server refused (e.g. `422 invalid_epub`); not retried automatically.
    private(set) var failedCount = 0
    private(set) var isUploading = false
    /// True while a backoff timer will restart the worker.
    var retryScheduled: Bool { wake != nil }

    @ObservationIgnored private weak var sync: ShpindexSyncCoordinator?
    @ObservationIgnored private let store: PersistenceActor
    @ObservationIgnored private let queue: ShpindexUploadQueueStore?
    @ObservationIgnored private let wait: Wait
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let jitter: () -> Double
    @ObservationIgnored private let maxChunkSize: Int
    @ObservationIgnored private let locate: FileLocator
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workerID = UUID()
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var rerun = false
    @ObservationIgnored nonisolated(unsafe) private var observer: (any NSObjectProtocol)?

    private static let logger = Logger(subsystem: "com.vreader.app", category: "ShpindexUpload")
    static let maxBackoff: Double = 300

    init(
        sync: ShpindexSyncCoordinator,
        store: PersistenceActor,
        queue: ShpindexUploadQueueStore? = ShpindexBookUploader.defaultQueue(),
        wait: @escaping Wait = { try await Task.sleep(for: $0) },
        now: @escaping () -> Date = Date.init,
        jitter: @escaping () -> Double = { Double.random(in: 0.5...1) },
        maxChunkSize: Int = ShpindexBookUpload.maxChunkSize,
        locate: @escaping FileLocator = ImportedBookFileURL.resolveExisting(fingerprintKey:format:)
    ) {
        self.sync = sync
        self.store = store
        self.queue = queue
        self.wait = wait
        self.now = now
        self.jitter = jitter
        self.maxChunkSize = maxChunkSize
        self.locate = locate
        observer = NotificationCenter.default.addObserver(forName: .bookDidImport, object: nil, queue: nil) { note in
            guard let key = note.userInfo?["fingerprintKey"] as? String else { return }
            Task { @MainActor [weak self] in self?.bookImported(key) }
        }
        if let account = sync.account { refreshCounts(account.tokenKey) }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private static func defaultQueue() -> ShpindexUploadQueueStore? {
        do {
            return ShpindexUploadQueueStore(directory: try ShpindexUploadQueueStore.defaultDirectory())
        } catch {
            logger.error("Upload queue unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Triggers

    /// Called when an account becomes active: runs the backfill sweep again.
    func accountDidSignIn(_ account: ShpindexAccount) {
        cancel()
        mutate(account.tokenKey) { $0.backfilled = false }
    }

    /// Queues a freshly imported (or re-imported) book for the current account.
    @discardableResult
    func bookImported(_ fingerprintKey: String) -> Task<Void, Never>? {
        guard fingerprintKey.hasPrefix("epub:"), let sync, !sync.isUpdatingAccount,
              let accountKey = sync.account?.tokenKey else { return nil }
        return Task { await self.enqueue(fingerprintKey, accountKey: accountKey) }
    }

    private func enqueue(_ fingerprintKey: String, accountKey: String) async {
        do {
            // Books 0025 downloads from Shpindex are linked by the library client itself.
            guard let candidate = try await store.shpindexUploadCandidate(fingerprintKey),
                  candidate.source != .shpindex, sync?.account?.tokenKey == accountKey else { return }
            mutate(accountKey) { $0.enqueue(fingerprintKey) }
            resume()
        } catch {
            Self.logger.error("Could not queue an imported book: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Starts the worker if the account can upload now; otherwise does nothing.
    func resume() {
        guard sync?.libraryAccount != nil else { return }
        guard worker == nil else {
            rerun = true
            return
        }
        let id = UUID()
        workerID = id
        isUploading = true
        worker = Task { [weak self] in
            await self?.work()
            self?.finish(id)
        }
    }

    /// Cancels in-flight work without waiting (re-login required).
    func cancel() {
        rerun = false
        wake?.cancel()
        wake = nil
        worker?.cancel()
        worker = nil
        workerID = UUID()
        isUploading = false
    }

    /// Cancels in-flight work and waits until no request is outstanding (sign-out).
    func stop() async {
        let running = worker
        cancel()
        await running?.value
        pendingCount = 0
        failedCount = 0
    }

    /// Waits until no worker runs (including a queued rerun). Used by tests.
    func idle() async {
        while let worker { await worker.value }
    }

    private func finish(_ id: UUID) {
        guard workerID == id else { return }
        worker = nil
        isUploading = false
        if rerun {
            rerun = false
            resume()
        }
    }

    // MARK: - Worker

    private func work() async {
        guard let sync, let account = sync.libraryAccount else { return }
        let session = sync.librarySession
        let key = account.tokenKey
        var linkedAny = false
        do {
            try await backfill(key, session: session)
            // Each entry gets at most one attempt per pass, so a queue file that
            // cannot be saved can never spin this loop.
            var tried = Set<String>()
            while let entry = nextDue(key, excluding: tried) {
                tried.insert(entry.fingerprintKey)
                try sync.checkLibrarySession(session)
                guard try await upload(entry, accountKey: key, session: session, sync: sync) else { break }
                linkedAny = true
            }
            scheduleWake(key)
        } catch {
            Self.logger.info("Book uploads paused: \(String(describing: error), privacy: .public)")
        }
        refreshCounts(key)
        // Lets ink sync pick up the new server ids right away.
        if linkedAny, !Task.isCancelled { sync.requestSync() }
    }

    private func backfill(_ key: String, session: UUID) async throws {
        guard let queue, !(try queue.load(accountKey: key)).backfilled else { return }
        let backlog = try await store.shpindexUploadBacklog()
        try sync?.checkLibrarySession(session)
        mutate(key) { state in
            backlog.forEach { state.enqueue($0) }
            state.backfilled = true
        }
    }

    private func nextDue(_ key: String, excluding tried: Set<String>) -> ShpindexUploadEntry? {
        let date = now()
        return load(key)?.entries.first {
            !$0.failed && !tried.contains($0.fingerprintKey) && ($0.notBefore ?? .distantPast) <= date
        }
    }

    /// Uploads one entry. Returns true to continue with the next entry, false to
    /// pause after a transient failure; throws when the account stopped (stop all).
    private func upload(
        _ entry: ShpindexUploadEntry, accountKey key: String, session: UUID, sync: ShpindexSyncCoordinator
    ) async throws -> Bool {
        let fingerprintKey = entry.fingerprintKey
        guard let candidate = try await store.shpindexUploadCandidate(fingerprintKey),
              let fingerprint = DocumentFingerprint(canonicalKey: fingerprintKey) else {
            mutate(key) { $0.remove(fingerprintKey) }
            return true
        }
        let client = ShpindexBookUpload(send: { method, path, headers, body in
            try await sync.sendLibrary(session: session, method: method, path: path, headers: headers, body: body)
        }, maxChunkSize: maxChunkSize)
        do {
            let book = try await client.run(
                file: locate(fingerprintKey, fingerprint.format.rawValue), fingerprint: fingerprint,
                filename: Self.filename(candidate.title), uploadID: entry.uploadID,
                onSession: { id in self.mutate(key) { $0.update(fingerprintKey) { $0.uploadID = id } } }
            )
            try sync.checkLibrarySession(session)
            try await store.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: key)
            mutate(key) { $0.remove(fingerprintKey) }
            return true
        } catch {
            return try handle(error, fingerprintKey: fingerprintKey, accountKey: key)
        }
    }

    private func handle(_ error: Error, fingerprintKey: String, accountKey key: String) throws -> Bool {
        switch error {
        case is CancellationError, ShpindexLibraryError.notSignedIn, ShpindexSyncError.unauthorized:
            throw error
        case ShpindexLibraryError.importFailed, ShpindexLibraryError.invalidBook:
            // The local book went away, or the server already tombstoned this book.
            mutate(key) { $0.remove(fingerprintKey) }
            return true
        case is ShpindexUploadError:
            Self.logger.error("Book upload refused: \(String(describing: error), privacy: .public)")
            mutate(key) { $0.update(fingerprintKey) { $0.failed = true } }
            return true
        default:
            let date = now()
            mutate(key) { state in
                state.update(fingerprintKey) { entry in
                    entry.attempts += 1
                    entry.notBefore = date.addingTimeInterval(self.backoff(after: entry.attempts, error: error))
                }
            }
            return false
        }
    }

    /// 1 s, 2 s, 4 s … capped at 5 min, with jitter; a server Retry-After wins when longer.
    func backoff(after attempts: Int, error: Error) -> TimeInterval {
        let exponential = min(Self.maxBackoff, pow(2, Double(max(0, attempts - 1)))) * jitter()
        guard case .retryAfter(_, let delay) = error as? ShpindexSyncError else { return exponential }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        return max(exponential, min(seconds, 3600))
    }

    private func scheduleWake(_ key: String) {
        wake?.cancel()
        wake = nil
        let next = load(key)?.entries.filter { !$0.failed }.compactMap(\.notBefore).min()
        guard let next else { return }
        let delay = max(1, next.timeIntervalSince(now()))
        let wait = wait
        wake = Task { [weak self] in
            do {
                try await wait(.seconds(delay))
            } catch {
                return
            }
            self?.resume()
        }
    }

    // MARK: - Queue file

    private func load(_ key: String) -> ShpindexUploadQueueState? {
        guard let queue else { return nil }
        do {
            return try queue.load(accountKey: key)
        } catch {
            Self.logger.error("Upload queue unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func mutate(_ key: String, _ change: (inout ShpindexUploadQueueState) -> Void) {
        guard let queue, var state = load(key) else { return }
        change(&state)
        do {
            try queue.save(state, accountKey: key)
        } catch {
            Self.logger.error("Upload queue not saved: \(error.localizedDescription, privacy: .public)")
        }
        refreshCounts(key, state: state)
    }

    private func refreshCounts(_ key: String, state: ShpindexUploadQueueState? = nil) {
        guard sync?.account?.tokenKey == key, let state = state ?? load(key) else { return }
        failedCount = state.entries.filter(\.failed).count
        pendingCount = state.entries.count - failedCount
    }

    /// The server only uses the name for display; keep it plain and short.
    static func filename(_ title: String) -> String {
        let cleaned = title.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !"/\\:".unicodeScalars.contains($0)
        }
        let base = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "book" : String(base.prefix(100))) + ".epub"
    }
}
