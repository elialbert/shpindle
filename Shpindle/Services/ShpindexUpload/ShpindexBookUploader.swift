// Purpose: Background uploader for phone-imported books (task 0029). Queues
// imports and a sweep of local books per account, uploads them one at a time
// with `ShpindexBookUpload`, links each to its server book id with 0025's
// linking, and retries transient failures with capped exponential backoff.
//
// Key decisions:
// - Every request goes through `ShpindexSyncCoordinator.sendLibrary`, which adds
//   the token only for the signed-in account's own server and fails once the
//   library session changes (sign-out, re-login, account switch).
// - The queue is stored per account, and each book is owned by the first account
//   it was queued for or linked to: another account never uploads it, so
//   switching accounts never moves one account's books to another.
// - Queue state is never held across an `await`: each change reloads, edits and
//   saves the file in one main-actor step.
// - Only `.rejected` is permanent; every other failure backs off and retries.
//   Cancellation (`CancellationError` or `URLError.cancelled`) changes nothing.
//
// @coordinates-with: ShpindexSyncCoordinator.swift, ShpindexBookUpload.swift,
//   ShpindexUploadQueue.swift, ShpindexBookUploader+Queue.swift,
//   PersistenceActor+ShpindexUpload.swift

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

    @ObservationIgnored weak var sync: ShpindexSyncCoordinator?
    @ObservationIgnored let store: PersistenceActor
    @ObservationIgnored let queue: ShpindexUploadQueueStore?
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored let jitter: () -> Double
    @ObservationIgnored private let wait: Wait
    @ObservationIgnored private let maxChunkSize: Int
    @ObservationIgnored private let locate: FileLocator
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workerID = UUID()
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var rerun = false
    @ObservationIgnored nonisolated(unsafe) private var observer: (any NSObjectProtocol)?

    static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexUpload")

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

    // MARK: - Triggers

    /// Called when an account becomes active. The next pass sweeps local books
    /// that belong to no account yet (e.g. imported while signed out).
    func accountDidSignIn(_ account: ShpindexAccount) {
        cancel()
        mutate(account.tokenKey) { $0.backfilled = false }
    }

    /// Queues a freshly imported (or re-imported) book for the current account.
    @discardableResult
    func bookImported(_ fingerprintKey: String) -> Task<Void, Never>? {
        // `libraryAccount` is nil while the account changes or needs signing in again.
        guard fingerprintKey.hasPrefix("epub:"), let sync, let accountKey = sync.libraryAccount?.tokenKey
        else { return nil }
        let session = sync.librarySession
        return Task { await self.enqueue(fingerprintKey, accountKey: accountKey, session: session) }
    }

    private func enqueue(_ fingerprintKey: String, accountKey: String, session: UUID) async {
        do {
            // Books 0025 downloads from Shpindex are linked by the library client itself.
            guard let candidate = try await store.shpindexUploadCandidate(fingerprintKey),
                  candidate.source != .shpindex else { return }
            // Sign-out, re-login or an account switch may have started while the
            // store answered: then the book is left for the next sign-in's sweep.
            guard let sync, sync.librarySession == session, sync.libraryAccount?.tokenKey == accountKey,
                  try owns(fingerprintKey, accountKey) else { return }
            mutate(accountKey) { $0.enqueue(fingerprintKey) }
            resume()
        } catch {
            Self.logger.error("Could not queue an imported book: \(error.localizedDescription, privacy: .private)")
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
        (pendingCount, failedCount) = (0, 0)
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

    /// `linked` to a server book; `skipped` (dropped, refused, or not this
    /// account's), go on; `pause` after a transient failure was given a backoff.
    private enum Outcome { case linked, skipped, pause }

    private func work() async {
        guard let sync, let account = sync.libraryAccount else { return }
        let session = sync.librarySession
        let key = account.tokenKey
        var linkedAny = false
        do {
            try await sweep(key, session: session)
            try await pruneRefused(key, session: session)
            // Each entry gets at most one attempt per pass, so a queue file that
            // cannot be saved can never spin this loop.
            var tried = Set<String>()
            while let entry = nextDue(key, excluding: tried) {
                tried.insert(entry.fingerprintKey)
                try sync.checkLibrarySession(session)
                let outcome = try await upload(entry, accountKey: key, session: session, sync: sync)
                if outcome == .linked { linkedAny = true }
                if outcome == .pause { break }
            }
            try sync.checkLibrarySession(session)
            wake = nextWake(key)
        } catch {
            Self.logger.info("Book uploads paused (\(String(describing: type(of: error)), privacy: .public))")
        }
        refreshCounts(key)
        // Lets ink sync pick up the new server ids; this does not restart uploads.
        if linkedAny, !Task.isCancelled, sync.librarySession == session { sync.requestInkSync() }
    }

    /// Queues local books that belong to no account yet; one sweep per sign-in.
    private func sweep(_ key: String, session: UUID) async throws {
        guard let queue, !(try queue.load(accountKey: key)).backfilled else { return }
        let linked = try await store.shpindexLinkedFingerprintKeys()
        let backlog = try await store.shpindexUploadBacklog()
        try sync?.checkLibrarySession(session)
        // Books linked now were linked by this account (an account switch resets links).
        // Throws when ownership is unavailable, so the sweep runs again next pass.
        try claim(linked, for: key)
        let mine = try claim(backlog, for: key)
        mutate(key) { state in
            mine.forEach { state.enqueue($0) }
            state.backfilled = true
        }
    }

    /// Drops refused entries whose book is gone (deleted, or linked another way), so the
    /// "couldn't upload" count in Settings clears itself.
    private func pruneRefused(_ key: String, session: UUID) async throws {
        let refused = (load(key)?.entries ?? []).filter(\.failed).map(\.fingerprintKey)
        var gone: [String] = []
        for fingerprintKey in refused {
            let candidate = try await store.shpindexUploadCandidate(fingerprintKey)
            if candidate == nil || candidate?.source == .shpindex { gone.append(fingerprintKey) }
        }
        try sync?.checkLibrarySession(session)
        guard !gone.isEmpty else { return }
        mutate(key) { state in gone.forEach { state.remove($0) } }
    }

    private func upload(
        _ entry: ShpindexUploadEntry, accountKey key: String, session: UUID, sync: ShpindexSyncCoordinator
    ) async throws -> Outcome {
        let fingerprintKey = entry.fingerprintKey
        let mine: Bool
        // Ownership unknown: keep the entry and retry later rather than drop it.
        do { mine = try owns(fingerprintKey, key) } catch {
            return try handle(error, fingerprintKey: fingerprintKey, accountKey: key)
        }
        guard mine, let candidate = try await store.shpindexUploadCandidate(fingerprintKey),
              candidate.source != .shpindex,
              let fingerprint = DocumentFingerprint(canonicalKey: fingerprintKey) else {
            mutate(key) { $0.remove(fingerprintKey) }
            return .skipped
        }
        let client = ShpindexBookUpload(send: { method, path, headers, body in
            try await sync.sendLibrary(session: session, method: method, path: path, headers: headers, body: body)
        }, maxChunkSize: maxChunkSize)
        do {
            let book = try await client.run(
                file: locate(fingerprintKey, fingerprint.format.rawValue), fingerprint: fingerprint,
                filename: Self.filename(candidate.title), resume: entry.session,
                onSession: { session in self.mutate(key) { $0.update(fingerprintKey) { $0.session = session } } }
            )
            try sync.checkLibrarySession(session)
            try await store.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: key)
            mutate(key) { $0.remove(fingerprintKey) }
            return .linked
        } catch {
            return try handle(error, fingerprintKey: fingerprintKey, accountKey: key)
        }
    }

    private func handle(_ error: Error, fingerprintKey: String, accountKey key: String) throws -> Outcome {
        // URLSession reports a cancelled task as `URLError(.cancelled)`, not `CancellationError`.
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        }
        switch error {
        case ShpindexLibraryError.notSignedIn, ShpindexSyncError.unauthorized:
            throw error
        case ShpindexLibraryError.importFailed, ShpindexLibraryError.invalidBook:
            // The local book went away, or the server already tombstoned this book.
            mutate(key) { $0.remove(fingerprintKey) }
            return .skipped
        case ShpindexUploadError.rejected(let status, _):
            Self.logger.error("Book upload refused (HTTP \(status, privacy: .public))")
            mutate(key) { $0.update(fingerprintKey) { $0.failed = true } }
            return .skipped
        default:
            let date = now()
            mutate(key) { state in
                state.update(fingerprintKey) { entry in
                    entry.attempts += 1
                    entry.notBefore = date.addingTimeInterval(self.backoff(after: entry.attempts, error: error))
                }
            }
            return .pause
        }
    }

    private func nextWake(_ key: String) -> Task<Void, Never>? {
        wake?.cancel()
        let next = load(key)?.entries.filter { !$0.failed }.compactMap(\.notBefore).min()
        guard let next else { return nil }
        let delay = max(1, next.timeIntervalSince(now()))
        let wait = wait
        return Task { [weak self] in
            do { try await wait(.seconds(delay)) } catch { return }
            // A wake cancelled as it fired must not clear the timer that replaced it.
            guard !Task.isCancelled else { return }
            self?.wake = nil
            self?.resume()
        }
    }

    func refreshCounts(_ key: String, state: ShpindexUploadQueueState? = nil) {
        guard sync?.account?.tokenKey == key, let state = state ?? load(key) else { return }
        failedCount = state.entries.filter(\.failed).count
        pendingCount = state.entries.count - failedCount
    }
}
