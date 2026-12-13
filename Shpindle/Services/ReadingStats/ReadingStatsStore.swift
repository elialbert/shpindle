// Purpose: Task 0180 — durable local state for reading sessions and reading
// status (shpindex §24.3, §24.4): the force-quit checkpoint of the open session,
// the session queue (kept until the server answers `applied` or a permanent
// `rejected`), the pulled `book_state` rows, and status edits waiting to push.
//
// Key decisions:
// - One JSON file per account (§24.1: one user's history), in Application
//   Support, written temp → F_FULLFSYNC → rename on this actor (never the main
//   thread). Signed out, nothing is kept. Not SwiftData: the queue is a separate
//   set from the outbox (§24.4) and must survive every outbox rebuild.
// - An op is frozen when first sent: its op id, book reference and (for a
//   status) `base_rev` never change, so a retry or a `pruned` resync replays it
//   unchanged (§9, §24.4). Only an epoch or tenant recovery re-sends, with a
//   fresh op id and the book as `book: {sha256}` (§24.4; status edits at
//   `base_rev` 0, §9).
// - A status edit carries the `base_rev` of the row the user edited, taken when
//   the edit starts, so a concurrent change on another device is a `conflict`,
//   never silently overwritten (§8). Later edits join it; a sent op is never
//   changed: the next edit starts a new op carrying every pending field.
// - Durability failures are surfaced: a feed or snapshot that cannot be saved
//   throws, so the sync cursor does not move past it (§9). Other writes are
//   retried on the next change; an unreadable file is moved aside, never
//   overwritten.
// - No cap on the queue: §24.4 keeps a session until the server answers.
//
// @coordinates-with: ReadingSessionMachine.swift, ReadingSessionRecorder.swift,
//   ShpindexInkSyncClient+ReadingStats.swift, PersistenceActor+ReadingStats.swift,
//   ShpindexSyncCoordinator.swift (account)

import CryptoKit
import Foundation
import OSLog

extension Notification.Name {
    /// Posted (off main) after a session was queued or a status edited: there is something to push.
    static let readingStatsDidChange = Notification.Name("shpindle.readingStatsDidChange")
}

/// Where a book stands on the server, for a push.
enum ReadingStatsBookLink: Sendable, Equatable {
    case linked(bookId: String)
    /// The server book was purged (§8): its sessions are dropped, never re-sent.
    case purged
    /// Never synced (a local-only book), or not yet uploaded.
    case unlinked

    var bookId: String? {
        if case .linked(let id) = self { return id }
        return nil
    }
}

protocol ReadingStatsBookResolving: Sendable {
    func readingStatsLink(fingerprintKey: String) async -> ReadingStatsBookLink
    /// The local book a server book id is linked to, if any.
    func readingStatsFingerprintKey(bookId: String) async -> String?
}

/// Which §9 full resync just completed.
enum ReadingStatsRecovery: Sendable, Equatable {
    case pruned
    /// Same tenant, server restored (`epoch_changed`).
    case epochChanged
    /// `tenant_changed` or `tenant_and_epoch_changed`.
    case tenantChanged
}

/// A pulled or pushed-back `book_state` row (§24.3).
struct ReadingStatsBookStateRow: Sendable, Equatable {
    let bookId: String
    let rev: Int64
    let deleted: Bool
    var status: ReadingStatus?
    var startedAt: String?
    var finishedAt: String?
}

extension ShpindexSyncChangeItem {
    func toReadingStatsBookState() -> ReadingStatsBookStateRow? {
        guard type == "book_state" else { return nil }
        let object: [String: ShpindexJSONValue]
        if case .object(let dict) = data { object = dict } else { object = [:] }
        var bookId = id
        if case .string(let value) = object["book_id"], !value.isEmpty { bookId = value }
        guard !bookId.isEmpty else { return nil }
        func string(_ key: String) -> String? {
            if case .string(let value) = object[key] { return value }
            return nil
        }
        return ReadingStatsBookStateRow(
            bookId: bookId, rev: rev, deleted: deleted,
            status: deleted ? nil : string("status").flatMap(ReadingStatus.init(rawValue:)),
            startedAt: deleted ? nil : string("started_at").flatMap { ReadingStatusDate.isValid($0) ? $0 : nil },
            finishedAt: deleted ? nil : string("finished_at").flatMap { ReadingStatusDate.isValid($0) ? $0 : nil }
        )
    }
}

/// One op the push sends, with what it maps back to.
struct ReadingStatsPushOp: Sendable {
    enum Target: Sendable, Hashable {
        case session(UUID)
        case status(fingerprintKey: String)
    }
    let opId: UUID
    let target: Target
    /// The server book id the op names, when it names one (results may omit it).
    let bookId: String?
    let json: ShpindexJSONValue
}

enum ReadingStatsStoreError: Error {
    case notSaved
}

actor ReadingStatsStore {
    /// The book an op names, frozen when it is first sent.
    struct BookRef: Codable, Sendable, Equatable {
        var bookId: String? = nil
        var sha256: String? = nil

        var json: (String, ShpindexJSONValue) {
            if let bookId { return ("book_id", .string(bookId)) }
            return ("book", .object(["sha256": .string(sha256 ?? "")]))
        }
    }

    struct QueuedSession: Codable, Sendable, Equatable {
        var session: ClosedReadingSession
        var opId: UUID?
        var ref: BookRef?
    }

    struct ServerState: Codable, Sendable, Equatable {
        var rev: Int64
        var status: ReadingStatus?
        var startedAt: String?
        var finishedAt: String?
    }

    struct StatusEdit: Codable, Sendable, Equatable {
        enum Field: String, Codable, Sendable { case status, startedAt, finishedAt }
        var changed: Set<Field> = []
        var status: ReadingStatus?
        var startedAt: String?
        var finishedAt: String?
        var opId = UUID()
        /// True once the op with `opId` was sent: it is never changed after that.
        var sent = false
        /// The rev of the row the user edited (§8 `base_rev`), 0 when there was none.
        var baseRev: Int64 = 0
        /// Set when sent, or by a §9 recovery (sha256).
        var ref: BookRef?
    }

    struct State: Codable, Sendable, Equatable {
        var version = 2
        var openSession: OpenReadingSession?
        var queue: [QueuedSession] = []
        /// By server book id.
        var serverStates: [String: ServerState] = [:]
        /// By local fingerprint key.
        var edits: [String: StatusEdit] = [:]
        /// Server book ids learnt from push results, for books not yet linked by the feed.
        var bookIds: [String: String] = [:]
    }

    /// Most ops one push request carries (§7.3 allows 500).
    static let maxOpsPerPush = 200

    private let directory: URL?
    private let resolver: (any ReadingStatsBookResolving)?
    private let logger = Logger(subsystem: "com.elialbert.shpindle", category: "ReadingSessions")
    private var accountKey: String?
    private var state = State()
    private var loaded = false
    /// The last save failed: the next change saves again.
    private var dirty = false
    private var recoverOpenSession: (@Sendable (OpenReadingSession) -> ClosedReadingSession?)?

    /// `directory` nil keeps everything in memory (tests, UI tests). Until an
    /// account is set (signed out), nothing is written.
    init(directory: URL?, resolver: (any ReadingStatsBookResolving)?, account: String? = nil) {
        self.directory = directory
        self.resolver = resolver
        accountKey = account
    }

    static func appSupportDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ReadingStats", isDirectory: true)
    }

    private var fileURL: URL? {
        guard let directory, let accountKey else { return nil }
        let digest = SHA256.hash(data: Data(accountKey.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("reading-stats-\(name).json")
    }

    // MARK: - Account (§24.1)

    /// The signed-in account (`ShpindexAccount.tokenKey`), or nil when signed out.
    /// Each account has its own sessions, statuses and checkpoint; a session
    /// left open by a force-quit in this account is closed now.
    func setAccount(_ key: String?) {
        guard key != accountKey else { return }
        if dirty { save() }
        accountKey = key
        state = State()
        loaded = false
        dirty = false
        recoverIfNeeded()
    }

    // MARK: - Sessions

    @discardableResult
    func saveCheckpoint(_ open: OpenReadingSession) -> Bool {
        load()
        state.openSession = open
        return save()
    }

    /// The session `open` ended; `closed` (if any) joins the push queue.
    /// False when it could not be saved (it stays queued in memory and is saved
    /// with the next change).
    @discardableResult
    func sessionEnded(_ open: OpenReadingSession, closed: ClosedReadingSession?) -> Bool {
        load()
        if state.openSession?.id == open.id { state.openSession = nil }
        if let closed { append(closed) }
        let saved = save()
        if closed != nil { NotificationCenter.default.post(name: .readingStatsDidChange, object: nil) }
        return saved
    }

    /// Installs how a force-quit checkpoint is closed and closes the current
    /// account's one, if any. Runs again for each account set later.
    func installRecovery(_ finalize: @escaping @Sendable (OpenReadingSession) -> ClosedReadingSession?) {
        recoverOpenSession = finalize
        recoverIfNeeded()
    }

    /// Closes a checkpoint left by a force-quit (at its last activity) and queues it.
    @discardableResult
    func recoverCheckpoint(_ finalize: @Sendable (OpenReadingSession) -> ClosedReadingSession?) -> ClosedReadingSession? {
        load()
        guard let open = state.openSession else { return nil }
        state.openSession = nil
        let closed = finalize(open)
        if let closed { append(closed) }
        save()
        logger.notice("Reading session recovered: \(open.id.uuidString.lowercased(), privacy: .public), book \(open.book.fingerprintKey, privacy: .public), duration \(closed?.durationSeconds ?? 0, privacy: .public) s, \(closed == nil ? "dropped" : "queued", privacy: .public)")
        if closed != nil { NotificationCenter.default.post(name: .readingStatsDidChange, object: nil) }
        return closed
    }

    private func recoverIfNeeded() {
        guard let finalize = recoverOpenSession else { return }
        recoverCheckpoint(finalize)
    }

    var queuedSessions: [QueuedSession] { load(); return state.queue }
    var checkpoint: OpenReadingSession? { load(); return state.openSession }
    var pendingEdits: [String: StatusEdit] { load(); return state.edits }

    private func append(_ closed: ClosedReadingSession) {
        guard !state.queue.contains(where: { $0.session.id == closed.id }) else { return }
        state.queue.append(QueuedSession(session: closed))
    }

    // MARK: - Status

    func statusInfo(fingerprintKey: String) async -> ReadingStatusInfo {
        let bookId = await linkedBookId(fingerprintKey)
        load()
        return effective(fingerprintKey, bookId: bookId)
    }

    /// §24.3 / task: the first open of a book with no status (or `want`) starts
    /// a read: `reading`, today's start date, and no finish date (S2: a re-read
    /// overwrites the pair).
    @discardableResult
    func bookOpened(fingerprintKey: String, today: String) async -> ReadingStatusInfo {
        let bookId = await linkedBookId(fingerprintKey)
        load()
        let current = effective(fingerprintKey, bookId: bookId)
        guard current.status == nil || current.status == .want else { return current }
        var edit = startEdit(fingerprintKey, bookId: bookId)
        edit.set(.status, status: .reading)
        edit.set(.startedAt, date: today)
        if current.finishedAt != nil { edit.set(.finishedAt, date: nil) }
        // Not pushed now: a sync while the book opens would compete with it. The
        // edit rides the next sync (the first page turn's position push).
        return commit(edit, fingerprintKey, bookId: bookId, pushNow: false)
    }

    /// The status picker. `reading` starts a fresh read (§24.3 S2: a re-read
    /// overwrites the pair); `finished` stamps today's date.
    @discardableResult
    func setStatus(_ status: ReadingStatus?, fingerprintKey: String, today: String) async -> ReadingStatusInfo {
        let bookId = await linkedBookId(fingerprintKey)
        load()
        let current = effective(fingerprintKey, bookId: bookId)
        guard current.status != status else { return current }
        var edit = startEdit(fingerprintKey, bookId: bookId)
        edit.set(.status, status: status)
        switch status {
        case .reading:
            edit.set(.startedAt, date: today)
            if current.finishedAt != nil { edit.set(.finishedAt, date: nil) }
        case .finished:
            edit.set(.finishedAt, date: today)
        case .want, .dnf, nil:
            break
        }
        return commit(edit, fingerprintKey, bookId: bookId)
    }

    private func startEdit(_ key: String, bookId: String?) -> StatusEdit {
        guard var edit = state.edits[key] else {
            var edit = StatusEdit()
            edit.baseRev = (bookId ?? state.bookIds[key]).flatMap { state.serverStates[$0]?.rev } ?? 0
            return edit
        }
        // A sent op is never modified: a new op carries every pending field, on
        // the same base the user edited (they have not seen a newer row).
        if edit.sent {
            edit.opId = UUID()
            edit.sent = false
            edit.ref = nil
        }
        return edit
    }

    private func commit(_ edit: StatusEdit, _ key: String, bookId: String?, pushNow: Bool = true) -> ReadingStatusInfo {
        state.edits[key] = edit
        save()
        let info = effective(key, bookId: bookId)
        logger.notice("Reading status: book \(key, privacy: .public) set to \(info.status?.rawValue ?? "none", privacy: .public)")
        if pushNow { NotificationCenter.default.post(name: .readingStatsDidChange, object: nil) }
        return info
    }

    private func effective(_ key: String, bookId: String?) -> ReadingStatusInfo {
        let base = (bookId ?? state.bookIds[key]).flatMap { state.serverStates[$0] }
        var info = ReadingStatusInfo(status: base?.status, startedAt: base?.startedAt, finishedAt: base?.finishedAt)
        if let edit = state.edits[key] {
            if edit.changed.contains(.status) { info.status = edit.status }
            if edit.changed.contains(.startedAt) { info.startedAt = edit.startedAt }
            if edit.changed.contains(.finishedAt) { info.finishedAt = edit.finishedAt }
        }
        return info
    }

    private func linkedBookId(_ key: String) async -> String? {
        if case .linked(let id) = await resolver?.readingStatsLink(fingerprintKey: key) { return id }
        return nil
    }

    // MARK: - Pull (§7.2, §9)

    /// Feed rows, applied before the sync store commits the page's cursor.
    /// Throws when they cannot be saved, so the cursor does not move past them.
    func applyFeed(_ rows: [ReadingStatsBookStateRow]) throws {
        guard !rows.isEmpty else { return }
        load()
        for row in rows { apply(row) }
        try saveOrThrow()
    }

    /// A completed §9 full resync, before the sync store applies it: `books`
    /// and `rows` are the snapshot's, and book links still describe the state
    /// before it (so evicted old-tenant books are still known).
    ///
    /// - `pruned`: pulled rows are replaced; queued sessions and status edits
    ///   are pushed unchanged (same op ids and payloads).
    /// - `epochChanged` / `tenantChanged`: sessions and edits on books purged in
    ///   the snapshot are dropped; after a tenant change so are those on
    ///   old-tenant books absent from the new snapshot (never-synced local
    ///   books are kept). The rest are re-sent with fresh op ids and the book
    ///   as `book: {sha256}`; status edits at `base_rev` 0 (§24.4, §9).
    /// - `epochChanged` also re-sends, with all their fields, the acknowledged
    ///   rows the restored server no longer has (§9).
    ///
    /// Throws when the result cannot be saved, so the resync is not committed.
    func applySnapshot(
        _ rows: [ReadingStatsBookStateRow], books: [ShpindexBookRecord], recovery: ReadingStatsRecovery
    ) async throws {
        load()
        guard recovery != .pruned else {
            replaceServerStates(rows, keepBookIds: true)
            try saveOrThrow()
            return
        }
        // Links as they were before the snapshot.
        var keyForBook: [String: String] = [:]
        if recovery == .epochChanged {
            let learnt = Dictionary(state.bookIds.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
            for bookId in state.serverStates.keys {
                if let key = learnt[bookId] {
                    keyForBook[bookId] = key
                } else if let key = await resolver?.readingStatsFingerprintKey(bookId: bookId) {
                    keyForBook[bookId] = key
                }
            }
        }
        load()
        let keys = Set(state.queue.map(\.session.fingerprintKey))
            .union(state.edits.keys).union(keyForBook.values)
        var resolved: [String: ReadingStatsBookLink] = [:]
        for key in keys {
            resolved[key] = await resolver?.readingStatsLink(fingerprintKey: key) ?? .unlinked
        }
        load()

        let links = resolved
        let index = SnapshotBooks(books)
        let isTenantChange = recovery == .tenantChanged
        let drop: (String) -> Bool = { key in
            let link = links[key] ?? .unlinked
            if link == .purged { return true }
            let bookId = link.bookId
            if index.isLive(key: key, bookId: bookId) { return false }
            if index.isPurged(key: key, bookId: bookId) { return true }
            // §9 / §24.4: an old-tenant book absent from the new snapshot was
            // evicted; a never-synced local book is kept.
            return isTenantChange && bookId != nil
        }

        let before = state.queue.count
        state.queue.removeAll { drop($0.session.fingerprintKey) }
        for i in state.queue.indices {
            state.queue[i].opId = UUID()
            state.queue[i].ref = Self.shaRef(state.queue[i].session.fingerprintKey)
        }
        let droppedSessions = before - state.queue.count

        var droppedEdits = 0
        for key in Array(state.edits.keys) where drop(key) {
            state.edits[key] = nil
            droppedEdits += 1
        }
        if recovery == .epochChanged {
            // Rows this device holds that the restored server lost: re-send them whole.
            let seen = Set(rows.map(\.bookId))
            for (bookId, server) in state.serverStates where !seen.contains(bookId) {
                guard let key = keyForBook[bookId], !drop(key),
                      server.status != nil || server.startedAt != nil || server.finishedAt != nil else { continue }
                var edit = state.edits[key] ?? StatusEdit()
                if !edit.changed.contains(.status) { edit.set(.status, status: server.status) }
                if !edit.changed.contains(.startedAt) { edit.set(.startedAt, date: server.startedAt) }
                if !edit.changed.contains(.finishedAt) { edit.set(.finishedAt, date: server.finishedAt) }
                state.edits[key] = edit
            }
        }
        for key in Array(state.edits.keys) {
            state.edits[key]?.opId = UUID()
            state.edits[key]?.sent = false
            state.edits[key]?.baseRev = 0
            state.edits[key]?.ref = Self.shaRef(key)
        }
        replaceServerStates(rows, keepBookIds: false)
        try saveOrThrow()
        logger.notice("Reading stats resync (\(String(describing: recovery), privacy: .public)): \(self.state.queue.count, privacy: .public) sessions and \(self.state.edits.count, privacy: .public) status edits to re-send, dropped \(droppedSessions, privacy: .public) sessions and \(droppedEdits, privacy: .public) edits on purged or evicted books")
    }

    private func replaceServerStates(_ rows: [ReadingStatsBookStateRow], keepBookIds: Bool) {
        state.serverStates = [:]
        if !keepBookIds { state.bookIds = [:] }
        for row in rows { apply(row) }
    }

    private func apply(_ row: ReadingStatsBookStateRow) {
        if row.deleted {
            state.serverStates[row.bookId] = nil
            return
        }
        if let existing = state.serverStates[row.bookId], existing.rev > row.rev { return }
        state.serverStates[row.bookId] = ServerState(
            rev: row.rev, status: row.status, startedAt: row.startedAt, finishedAt: row.finishedAt
        )
    }

    private struct SnapshotBooks {
        var liveIds = Set<String>(), liveShas = Set<String>(), liveKeys = Set<String>()
        var purgedIds = Set<String>(), purgedShas = Set<String>(), purgedKeys = Set<String>()

        init(_ books: [ShpindexBookRecord]) {
            for book in books {
                let sha = book.fileSha256?.lowercased()
                if book.purged {
                    purgedIds.insert(book.bookId)
                    if let sha, !sha.isEmpty { purgedShas.insert(sha) }
                    if let key = book.fingerprintKey, !key.isEmpty { purgedKeys.insert(key) }
                } else {
                    liveIds.insert(book.bookId)
                    if let sha, !sha.isEmpty { liveShas.insert(sha) }
                    if let key = book.fingerprintKey, !key.isEmpty { liveKeys.insert(key) }
                }
            }
        }

        func isLive(key: String, bookId: String?) -> Bool {
            if let bookId, liveIds.contains(bookId) { return true }
            if liveKeys.contains(key) { return true }
            return ReadingStatsStore.sha(key).map(liveShas.contains) ?? false
        }

        func isPurged(key: String, bookId: String?) -> Bool {
            if let bookId, purgedIds.contains(bookId) { return true }
            if purgedKeys.contains(key) { return true }
            return ReadingStatsStore.sha(key).map(purgedShas.contains) ?? false
        }
    }

    // MARK: - Push (§24.4, §7.3)

    /// Builds the ops for the next push request: pending status edits, then
    /// queued sessions, skipping `attempted` (already sent in this sync cycle,
    /// so one that keeps answering `retry` never blocks the rest). Sessions on a
    /// purged book are dropped. An op is frozen when first claimed.
    func claimPushOps(excluding attempted: Set<ReadingStatsPushOp.Target> = []) async -> [ReadingStatsPushOp] {
        load()
        let editKeys = state.edits.keys.sorted().filter { !attempted.contains(.status(fingerprintKey: $0)) }
        let sessionIds = state.queue.map(\.session.id).filter { !attempted.contains(.session($0)) }
        var linkKeys = Set(editKeys)
        for entry in state.queue where sessionIds.contains(entry.session.id) {
            linkKeys.insert(entry.session.fingerprintKey)
        }
        var links: [String: ReadingStatsBookLink] = [:]
        for key in linkKeys {
            links[key] = await resolver?.readingStatsLink(fingerprintKey: key) ?? .unlinked
        }
        load()
        var ops: [ReadingStatsPushOp] = []
        for key in editKeys where ops.count < Self.maxOpsPerPush {
            guard var edit = state.edits[key] else { continue }
            let link = links[key] ?? .unlinked
            if link == .purged {
                state.edits[key] = nil
                logger.notice("Reading status edit dropped: its book was purged")
                continue
            }
            if edit.ref == nil { edit.ref = bookRef(key, link: link) }
            guard let ref = edit.ref else { continue }
            edit.sent = true
            state.edits[key] = edit
            ops.append(ReadingStatsPushOp(
                opId: edit.opId, target: .status(fingerprintKey: key), bookId: ref.bookId,
                json: Self.statusOp(edit, ref: ref)
            ))
        }
        var dropped: [UUID] = []
        for id in sessionIds where ops.count < Self.maxOpsPerPush {
            guard let index = state.queue.firstIndex(where: { $0.session.id == id }) else { continue }
            var entry = state.queue[index]
            let link = links[entry.session.fingerprintKey] ?? .unlinked
            if link == .purged {
                dropped.append(id)
                continue
            }
            if entry.ref == nil { entry.ref = bookRef(entry.session.fingerprintKey, link: link) }
            guard let ref = entry.ref else { continue }
            let opId = entry.opId ?? UUID()
            entry.opId = opId
            state.queue[index] = entry
            ops.append(ReadingStatsPushOp(
                opId: opId, target: .session(id), bookId: ref.bookId,
                json: Self.sessionOp(entry.session, opId: opId, ref: ref)
            ))
        }
        if !dropped.isEmpty {
            state.queue.removeAll { dropped.contains($0.session.id) }
            for id in dropped {
                logger.notice("Reading session \(id.uuidString.lowercased(), privacy: .public) dropped: book purged")
            }
        }
        save()
        return ops
    }

    private func bookRef(_ key: String, link: ReadingStatsBookLink) -> BookRef? {
        if case .linked(let id) = link { return BookRef(bookId: id) }
        if let id = state.bookIds[key] { return BookRef(bookId: id) }
        return Self.shaRef(key)
    }

    static func sha(_ key: String) -> String? {
        guard let sha = DocumentFingerprint(canonicalKey: key)?.contentSHA256.lowercased(), sha.count == 64 else {
            return nil
        }
        return sha
    }

    private static func shaRef(_ key: String) -> BookRef? {
        sha(key).map { BookRef(sha256: $0) }
    }

    private static func sessionOp(_ session: ClosedReadingSession, opId: UUID, ref: BookRef) -> ShpindexJSONValue {
        var fields: [String: ShpindexJSONValue] = [
            "client_started_at": .string(ShpindexWireDate.format(session.startedAt)),
            "duration_s": .int(Int64(session.durationSeconds)),
            "start_progression": .double(session.startProgression),
            "end_progression": .double(session.endProgression),
        ]
        if let pages = session.pages { fields["pages"] = .double(pages) }
        let (refKey, refValue) = ref.json
        return .object([
            "op_id": .string(opId.uuidString.lowercased()),
            "type": .string("session"),
            "action": .string("add"),
            "id": .string(session.id.uuidString.lowercased()),
            refKey: refValue,
            "fields": .object(fields),
        ])
    }

    private static func statusOp(_ edit: StatusEdit, ref: BookRef) -> ShpindexJSONValue {
        var fields: [String: ShpindexJSONValue] = [:]
        func value(_ string: String?) -> ShpindexJSONValue { string.map { .string($0) } ?? .null }
        if edit.changed.contains(.status) { fields["status"] = value(edit.status?.rawValue) }
        if edit.changed.contains(.startedAt) { fields["started_at"] = value(edit.startedAt) }
        if edit.changed.contains(.finishedAt) { fields["finished_at"] = value(edit.finishedAt) }
        let (refKey, refValue) = ref.json
        return .object([
            "op_id": .string(edit.opId.uuidString.lowercased()),
            "type": .string("book_state"),
            "action": .string("update"),
            refKey: refValue,
            "base_rev": .int(edit.baseRev),
            "fields": .object(fields),
        ])
    }

    // MARK: - Push results

    enum SessionOutcome: Sendable { case applied, dropped(String), retry }

    func sessionResult(_ id: UUID, opId: UUID, outcome: SessionOutcome) {
        load()
        guard let index = state.queue.firstIndex(where: { $0.session.id == id }) else { return }
        let entry = state.queue[index]
        switch outcome {
        case .applied:
            state.queue.remove(at: index)
            logger.notice("Reading session pushed: \(id.uuidString.lowercased(), privacy: .public), book \(entry.session.fingerprintKey, privacy: .public), duration \(entry.session.durationSeconds, privacy: .public) s, progression \(entry.session.startProgression, privacy: .public) -> \(entry.session.endProgression, privacy: .public)")
        case .dropped(let reason):
            state.queue.remove(at: index)
            logger.error("Reading session \(id.uuidString.lowercased(), privacy: .public) dropped by the server: \(reason, privacy: .public)")
        case .retry:
            break   // kept frozen: the same op goes again
        }
        save()
    }

    enum StatusOutcome: Sendable {
        /// `applied` or `merged`; `row` is the entity when the server sent one.
        case applied(bookId: String?, rev: Int64?, row: ReadingStatsBookStateRow?)
        case conflict(row: ReadingStatsBookStateRow?)
        case gone(bookId: String?)
        case rejected(String)
        case retry
    }

    func statusResult(fingerprintKey key: String, opId: UUID, outcome: StatusOutcome) {
        load()
        let current = state.edits[key]
        let isCurrentOp = current?.opId == opId
        switch outcome {
        case .applied(let bookId, let rev, let row):
            if let bookId { state.bookIds[key] = bookId }
            if let row {
                apply(row)
            } else if let bookId, let rev, let sent = current, isCurrentOp {
                var server = state.serverStates[bookId] ?? ServerState(rev: 0)
                if sent.changed.contains(.status) { server.status = sent.status }
                if sent.changed.contains(.startedAt) { server.startedAt = sent.startedAt }
                if sent.changed.contains(.finishedAt) { server.finishedAt = sent.finishedAt }
                server.rev = max(server.rev, rev)
                state.serverStates[bookId] = server
            }
            if isCurrentOp { state.edits[key] = nil }
        case .conflict(let row):
            // §7.3: book states adopt the server entity.
            if let row { apply(row) }
            if isCurrentOp { state.edits[key] = nil }
            logger.notice("Reading status conflict on book \(key, privacy: .public): kept the server value")
        case .gone(let bookId):
            if let bookId { state.serverStates[bookId] = nil }
            if isCurrentOp { state.edits[key] = nil }
        case .rejected(let code):
            if isCurrentOp { state.edits[key] = nil }
            logger.error("Reading status op rejected for book \(key, privacy: .public): \(code, privacy: .public)")
        case .retry:
            break   // kept frozen: the same op goes again
        }
        save()
    }

    // MARK: - File

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            state = try JSONDecoder().decode(State.self, from: data)
        } catch {
            // Never overwrite what could not be read: keep it beside, start empty.
            let aside = fileURL.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            logger.error("Reading stats file unreadable; moved aside, starting empty")
        }
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try saveOrThrow()
            return true
        } catch {
            return false
        }
    }

    private func saveOrThrow() throws {
        do {
            try write()
            dirty = false
        } catch {
            dirty = true
            logger.error("Reading stats file not saved; will retry with the next change")
            throw error
        }
    }

    private func write() throws {
        guard let fileURL else { return }
        let data = try JSONEncoder().encode(state)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let temp = fileURL.appendingPathExtension("tmp")
        try data.write(to: temp)
        Self.flush(path: temp.path)
        guard rename(temp.path, fileURL.path) == 0 else { throw ReadingStatsStoreError.notSaved }
        Self.flush(path: fileURL.deletingLastPathComponent().path)
    }

    private static func flush(path: String) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
    }
}

private extension ReadingStatsStore.StatusEdit {
    mutating func set(_ field: Field, status: ReadingStatus?) {
        changed.insert(field)
        self.status = status
    }

    mutating func set(_ field: Field, date: String?) {
        changed.insert(field)
        switch field {
        case .startedAt: startedAt = date
        case .finishedAt: finishedAt = date
        case .status: break
        }
    }
}
