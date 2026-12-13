// Purpose: Task 0180 — durable local state for reading sessions and reading
// status (shpindex §24.3, §24.4): the force-quit checkpoint of the open session,
// the session queue (kept until the server answers `applied` or a permanent
// `rejected`), the pulled `book_state` rows, and status edits waiting to push.
//
// Key decisions:
// - One small JSON file in Application Support, written temp → F_FULLFSYNC →
//   rename on every change, on this actor (never the main thread). Not
//   SwiftData: the queue is a separate set from the outbox (§24.4) and must
//   survive every outbox rebuild.
// - A session keeps its client UUID and fields for life. Its `op_id` is reused
//   only while the op is byte-for-byte the same (same book reference); any
//   change mints a new one, so a resend never meets `op_id_reused`. The session
//   UUID is what makes replays idempotent (§24.4).
// - A status edit is a `book_state/update` with only the changed fields
//   (explicit null clears). A sent edit is never changed: a later edit starts a
//   new op carrying all pending fields.
// - Book links come from the sync store (`ReadingStatsBookResolving`) at push
//   time, so a book uploaded after the session was recorded is sent by id.
//
// @coordinates-with: ReadingSessionMachine.swift, ReadingSessionRecorder.swift,
//   ShpindexInkSyncClient+ReadingStats.swift, PersistenceActor+ReadingStats.swift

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
    case unlinked
}

protocol ReadingStatsBookResolving: Sendable {
    func readingStatsLink(fingerprintKey: String) async -> ReadingStatsBookLink
    func readingStatsTenantId() async -> String?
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
    enum Target: Sendable, Equatable {
        case session(UUID)
        case status(fingerprintKey: String)
    }
    let opId: UUID
    let target: Target
    /// The server book id the op names, when it names one (results may omit it).
    let bookId: String?
    let json: ShpindexJSONValue
}

actor ReadingStatsStore {
    struct QueuedSession: Codable, Sendable, Equatable {
        var session: ClosedReadingSession
        /// The tenant the session was recorded in, when known (§9 eviction).
        var tenantId: String?
        var opId: UUID?
        /// The book reference the op with `opId` carries.
        var sentRef: String?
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
        var sent = false
        /// Book reference and base rev the sent op carried.
        var sentKey: String?
    }

    struct State: Codable, Sendable, Equatable {
        var version = 1
        var openSession: OpenReadingSession?
        var queue: [QueuedSession] = []
        /// By server book id.
        var serverStates: [String: ServerState] = [:]
        /// By local fingerprint key.
        var edits: [String: StatusEdit] = [:]
        /// Server book ids learnt from push results, for books not yet linked by the feed.
        var bookIds: [String: String] = [:]
    }

    /// Most sessions kept while offline; the oldest go first.
    static let maxQueuedSessions = 5000
    /// Most ops one push request carries (§7.3 allows 500).
    static let maxOpsPerPush = 200

    private let fileURL: URL?
    private let resolver: (any ReadingStatsBookResolving)?
    private let logger = Logger(subsystem: "com.elialbert.shpindle", category: "ReadingSessions")
    private var state = State()
    private var loaded = false

    /// `directory` nil keeps everything in memory (tests).
    init(directory: URL?, resolver: (any ReadingStatsBookResolving)?) {
        fileURL = directory?.appendingPathComponent("reading-stats.json")
        self.resolver = resolver
    }

    static func appSupportDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ReadingStats", isDirectory: true)
    }

    // MARK: - Sessions

    func saveCheckpoint(_ open: OpenReadingSession) {
        load()
        state.openSession = open
        persist()
    }

    /// The session `open` ended; `closed` (if any) joins the push queue.
    func sessionEnded(_ open: OpenReadingSession, closed: ClosedReadingSession?) async {
        let tenant = closed == nil ? nil : await resolver?.readingStatsTenantId()
        load()
        if state.openSession?.id == open.id { state.openSession = nil }
        if let closed { append(closed, tenantId: tenant) }
        persist()
        if closed != nil { NotificationCenter.default.post(name: .readingStatsDidChange, object: nil) }
    }

    /// Closes a checkpoint left by a force-quit (at its last activity) and queues it.
    @discardableResult
    func recoverCheckpoint(_ finalize: @Sendable (OpenReadingSession) -> ClosedReadingSession?) async -> ClosedReadingSession? {
        load()
        guard let open = state.openSession else { return nil }
        let tenant = await resolver?.readingStatsTenantId()
        load()
        guard state.openSession?.id == open.id else { return nil }
        state.openSession = nil
        let closed = finalize(open)
        if let closed { append(closed, tenantId: tenant) }
        persist()
        logger.notice("Reading session recovered: \(open.id.uuidString.lowercased(), privacy: .public), book \(open.book.fingerprintKey, privacy: .public), duration \(closed?.durationSeconds ?? 0, privacy: .public) s, \(closed == nil ? "dropped" : "queued", privacy: .public)")
        if closed != nil { NotificationCenter.default.post(name: .readingStatsDidChange, object: nil) }
        return closed
    }

    var queuedSessions: [QueuedSession] { load(); return state.queue }
    var checkpoint: OpenReadingSession? { load(); return state.openSession }

    private func append(_ closed: ClosedReadingSession, tenantId: String?) {
        guard !state.queue.contains(where: { $0.session.id == closed.id }) else { return }
        state.queue.append(QueuedSession(session: closed, tenantId: tenantId))
        if state.queue.count > Self.maxQueuedSessions {
            let dropped = state.queue.count - Self.maxQueuedSessions
            state.queue.removeFirst(dropped)
            logger.error("Reading session queue full: dropped \(dropped, privacy: .public) oldest")
        }
    }

    // MARK: - Status

    func statusInfo(fingerprintKey: String) async -> ReadingStatusInfo {
        let bookId = await linkedBookId(fingerprintKey)
        load()
        return effective(fingerprintKey, bookId: bookId)
    }

    /// §24.3 / task: the first open of a book with no status (or `want`) starts it.
    @discardableResult
    func bookOpened(fingerprintKey: String, today: String) async -> ReadingStatusInfo {
        let bookId = await linkedBookId(fingerprintKey)
        load()
        let current = effective(fingerprintKey, bookId: bookId)
        guard current.status == nil || current.status == .want else { return current }
        var edit = startEdit(fingerprintKey)
        edit.set(.status, status: .reading)
        edit.set(.startedAt, date: today)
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
        var edit = startEdit(fingerprintKey)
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

    private func startEdit(_ key: String) -> StatusEdit {
        guard var edit = state.edits[key] else { return StatusEdit() }
        // A sent op is never modified: the new op carries every pending field.
        if edit.sent {
            edit.opId = UUID()
            edit.sent = false
            edit.sentKey = nil
        }
        return edit
    }

    private func commit(_ edit: StatusEdit, _ key: String, bookId: String?, pushNow: Bool = true) -> ReadingStatusInfo {
        state.edits[key] = edit
        persist()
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
    func applyFeed(_ rows: [ReadingStatsBookStateRow]) {
        guard !rows.isEmpty else { return }
        load()
        for row in rows { apply(row) }
        persist()
    }

    /// A full resync snapshot (§9) replaces every pulled row. Queued sessions
    /// keep their UUID and fields; after an epoch or tenant change they go out
    /// with fresh op ids (§24.4).
    func applySnapshot(_ rows: [ReadingStatsBookStateRow], freshOpIds: Bool) {
        load()
        state.serverStates = [:]
        state.bookIds = [:]
        for row in rows { apply(row) }
        if freshOpIds {
            for index in state.queue.indices {
                state.queue[index].opId = nil
                state.queue[index].sentRef = nil
            }
            for key in state.edits.keys {
                state.edits[key]?.opId = UUID()
                state.edits[key]?.sent = false
                state.edits[key]?.sentKey = nil
            }
        }
        persist()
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

    // MARK: - Push (§24.4, §7.3)

    /// Builds the ops for the next push: queued sessions (dropping those whose
    /// book was purged, or evicted by a tenant change) and pending status edits.
    func claimPushOps(tenantId: String?) async -> [ReadingStatsPushOp] {
        load()
        let sessionIds = state.queue.map(\.session.id)
        let editKeys = Array(state.edits.keys).sorted()
        var links: [String: ReadingStatsBookLink] = [:]
        for key in Set(state.queue.map(\.session.fingerprintKey)).union(editKeys) {
            links[key] = await resolver?.readingStatsLink(fingerprintKey: key) ?? .unlinked
        }
        load()
        var ops: [ReadingStatsPushOp] = []
        var dropped: [UUID] = []
        for id in sessionIds {
            guard ops.count < Self.maxOpsPerPush,
                  let index = state.queue.firstIndex(where: { $0.session.id == id }) else { continue }
            var entry = state.queue[index]
            let link = links[entry.session.fingerprintKey] ?? .unlinked
            if link == .purged {
                dropped.append(id)
                continue
            }
            if let recorded = entry.tenantId, let tenantId, recorded != tenantId, !isLinked(link) {
                dropped.append(id)   // §9: the book left with the old tenant
                continue
            }
            guard let ref = bookRef(entry.session.fingerprintKey, link: link) else { continue }
            if entry.opId == nil || entry.sentRef != ref.key {
                entry.opId = UUID()
                entry.sentRef = ref.key
            }
            if entry.tenantId == nil { entry.tenantId = tenantId }
            state.queue[index] = entry
            ops.append(ReadingStatsPushOp(
                opId: entry.opId!, target: .session(id), bookId: ref.bookId,
                json: Self.sessionOp(entry, opId: entry.opId!, ref: ref)
            ))
        }
        if !dropped.isEmpty {
            state.queue.removeAll { dropped.contains($0.session.id) }
            for id in dropped {
                logger.notice("Reading session \(id.uuidString.lowercased(), privacy: .public) dropped: book purged or left the tenant")
            }
        }
        for key in editKeys where ops.count < Self.maxOpsPerPush {
            guard var edit = state.edits[key] else { continue }
            let link = links[key] ?? .unlinked
            if link == .purged {
                state.edits[key] = nil
                continue
            }
            guard let ref = bookRef(key, link: link) else { continue }
            let baseRev = ref.bookId.flatMap { state.serverStates[$0]?.rev } ?? 0
            let sentKey = "\(ref.key)@\(baseRev)"
            if edit.sent, edit.sentKey != sentKey { edit.opId = UUID() }
            edit.sent = true
            edit.sentKey = sentKey
            state.edits[key] = edit
            ops.append(ReadingStatsPushOp(
                opId: edit.opId, target: .status(fingerprintKey: key), bookId: ref.bookId,
                json: Self.statusOp(edit, ref: ref, baseRev: baseRev)
            ))
        }
        persist()
        return ops
    }

    private func isLinked(_ link: ReadingStatsBookLink) -> Bool {
        if case .linked = link { return true }
        return false
    }

    private struct BookRef {
        let bookId: String?
        let sha256: String?
        var key: String { bookId.map { "id:\($0)" } ?? "sha:\(sha256 ?? "")" }
        var json: (String, ShpindexJSONValue) {
            if let bookId { return ("book_id", .string(bookId)) }
            return ("book", .object(["sha256": .string(sha256 ?? "")]))
        }
    }

    private func bookRef(_ key: String, link: ReadingStatsBookLink) -> BookRef? {
        if case .linked(let id) = link { return BookRef(bookId: id, sha256: nil) }
        if let id = state.bookIds[key] { return BookRef(bookId: id, sha256: nil) }
        guard let sha = DocumentFingerprint(canonicalKey: key)?.contentSHA256.lowercased(),
              sha.count == 64 else { return nil }
        return BookRef(bookId: nil, sha256: sha)
    }

    private static func sessionOp(_ entry: QueuedSession, opId: UUID, ref: BookRef) -> ShpindexJSONValue {
        let session = entry.session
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

    private static func statusOp(_ edit: StatusEdit, ref: BookRef, baseRev: Int64) -> ShpindexJSONValue {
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
            "base_rev": .int(baseRev),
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
            break
        }
        persist()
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
            // Not stored by the server: the same op may change before it is resent.
            if isCurrentOp { state.edits[key]?.sent = false }
        }
        persist()
    }

    // MARK: - File

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 32_000_000 else { return }
        do {
            state = try JSONDecoder().decode(State.self, from: data)
        } catch {
            logger.error("Reading stats file unreadable; starting empty")
        }
    }

    private func persist() {
        guard let fileURL else { return }
        do {
            let data = try JSONEncoder().encode(state)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let temp = fileURL.appendingPathExtension("tmp")
            try data.write(to: temp)
            Self.flush(path: temp.path)
            guard rename(temp.path, fileURL.path) == 0 else {
                logger.error("Reading stats file not saved: rename failed")
                return
            }
            Self.flush(path: fileURL.deletingLastPathComponent().path)
        } catch {
            logger.error("Reading stats file not saved")
        }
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
