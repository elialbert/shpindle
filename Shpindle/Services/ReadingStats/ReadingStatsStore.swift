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
// - Every write names the account it was made in (the recorder captures it on
//   the main thread with the event). A write that lands after an account switch
//   goes to its own account's file (a status edit is dropped instead), never
//   into the new account.
// - Every session, checkpoint and status edit carries its origin: the tenant,
//   epoch and server book id it was written under (read with the link in one
//   sync-store read). Each claim compares an item's origin with the current
//   context and applies §24.4 / §9 then: same context → the frozen op goes
//   again unchanged (a retry, a `pruned` resync); another epoch → fresh op id,
//   `book: {sha256}`, status at `base_rev` 0; another tenant → the same, except
//   an item on an old-tenant book the new tenant does not have is dropped
//   (never-synced local books are kept; the last tenant-change snapshot's live
//   files decide, not links that appear later); a purged book → dropped. So
//   an item written at any moment of a resync, or kept in another account's
//   file while that account was away, is judged by where it was written. Items
//   whose link was not read in this claim wait for the next one. An explicit
//   `epoch_changed` recovery also re-makes everything queued at once, since a
//   restore can keep the epoch string (§9: `rev > head_rev`).
// - A status edit carries the `base_rev` of the row the user edited, taken when
//   the edit starts, so a concurrent change on another device is a `conflict`,
//   never silently overwritten (§8). A sent op is never changed: the next edit
//   starts a new op carrying every pending field.
// - Sessions are claimed round-robin across requests and syncs, so every one is
//   tried even when hundreds keep answering `retry` (§24.4: a session never
//   blocks other ops). Status edits go first.
// - Durability: a feed or snapshot that cannot be saved throws, so the sync
//   cursor does not move past it (§9). Any other failed save keeps the state in
//   memory (per account, also across a switch) and is retried on a timer; an
//   unreadable file is moved aside, never overwritten.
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

/// The sync store's state, read in one go with the links asked for.
struct ReadingStatsContext: Sendable, Equatable {
    /// Whose sync state it is (`ShpindexAccount.tokenKey`); nil when unowned.
    var account: String?
    /// Nil until the account's first pull.
    var tenant: String?
    var epoch: String?
    var links: [String: ReadingStatsBookLink] = [:]

    func link(_ key: String) -> ReadingStatsBookLink { links[key] ?? .unlinked }
}

protocol ReadingStatsBookResolving: Sendable {
    /// The sync context and the links of `fingerprintKeys` (an entry for each).
    func readingStatsContext(fingerprintKeys: Set<String>) async -> ReadingStatsContext
    /// The local book a server book id is linked to, if any.
    func readingStatsFingerprintKey(bookId: String) async -> String?
}

/// Which account a write belongs to.
enum ReadingStatsOwner: Sendable, Equatable {
    /// Whichever account is active when the write lands (tests, recovery).
    case active
    /// The account signed in when the event happened; nil when signed out.
    case account(String?)
}

/// Which §9 full resync just completed.
enum ReadingStatsRecovery: Sendable, Equatable {
    case pruned
    /// Same tenant, server restored (`epoch_changed`).
    case epochChanged
    /// `tenant_changed` or `tenant_and_epoch_changed`.
    case tenantChanged
}

/// The tenant and epoch pulled rows come from.
struct ReadingStatsServerContext: Codable, Sendable, Equatable {
    var tenant: String?
    var epoch: String?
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

    /// Where an item was written (or last reconciled): the tenant and epoch,
    /// and the server book its book was linked to then. Nil when unknown (a
    /// write kept for an account that was not active, or a §9 rebuild): such an
    /// item is treated as being on a local book.
    struct Origin: Codable, Sendable, Equatable {
        var tenant: String?
        var epoch: String?
        var bookId: String?
    }

    struct QueuedSession: Codable, Sendable, Equatable {
        var session: ClosedReadingSession
        var opId: UUID?
        var ref: BookRef?
        var origin: Origin?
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
        /// Set when sent, or by a §9 re-send (sha256).
        var ref: BookRef?
        var origin: Origin?
    }

    struct State: Codable, Sendable, Equatable {
        var version = 3
        var openSession: OpenReadingSession?
        var openOrigin: Origin?
        var queue: [QueuedSession] = []
        /// By server book id.
        var serverStates: [String: ServerState] = [:]
        /// Where `serverStates` were pulled from.
        var serverContext: ReadingStatsServerContext?
        /// By local fingerprint key.
        var edits: [String: StatusEdit] = [:]
        /// Server book ids learnt from push results, for books not yet linked by the feed.
        var bookIds: [String: String] = [:]
        /// The last completed tenant-change snapshot: an old-tenant item is kept
        /// only if its file was live there, whatever links appear later (§24.4).
        var tenantSnapshot: TenantSnapshot?
        /// Rows held from another epoch while a full pull from the start runs
        /// (an account back after its server was restored): what the pull does
        /// not bring back is re-sent when it completes (§9).
        var baseline: Baseline?
    }

    struct TenantSnapshot: Codable, Sendable, Equatable {
        var tenant: String?
        var liveShas: Set<String>
    }

    struct Baseline: Codable, Sendable, Equatable {
        var serverStates: [String: ServerState]
        var bookIds: [String: String]
        /// Book ids the pull brought (tombstones included).
        var seen: Set<String> = []
    }

    /// Most ops one push request carries (§7.3 allows 500).
    static let maxOpsPerPush = 200

    private let directory: URL?
    private let resolver: (any ReadingStatsBookResolving)?
    private let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ReadingSessions")
    private var accountKey: String?
    private var state = State()
    private var loaded = false
    /// The active partition's last save failed: it is saved again (timer or next change).
    private var dirty = false
    /// Other accounts' partitions not saved yet (a failed save before a switch,
    /// or a write that raced one). Saved by the retry timer; used when the
    /// account is active again.
    private var unsaved: [String: State] = [:]
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private let retryDelay: Duration
    /// Where the next claim starts in the session queue (round robin).
    private var rotation = 0
    private var recoverOpenSession: (@Sendable (OpenReadingSession) -> ClosedReadingSession?)?

    /// `directory` nil keeps everything in memory (tests, UI tests). Until an
    /// account is set (signed out), nothing is written.
    init(
        directory: URL?, resolver: (any ReadingStatsBookResolving)?, account: String? = nil,
        retryDelay: Duration = .seconds(5)
    ) {
        self.directory = directory
        self.resolver = resolver
        self.retryDelay = retryDelay
        accountKey = account
    }

    static func appSupportDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ReadingStats", isDirectory: true)
    }

    private func fileURL(_ account: String?) -> URL? {
        guard let directory, let account else { return nil }
        let digest = SHA256.hash(data: Data(account.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("reading-stats-\(name).json")
    }

    // MARK: - Account (§24.1)

    /// The signed-in account (`ShpindexAccount.tokenKey`), or nil when signed out.
    /// Each account has its own sessions, statuses and checkpoint; a session
    /// left open by a force-quit in this account is closed now. A partition
    /// that could not be saved is kept in memory and saved later, never lost.
    func setAccount(_ key: String?) {
        guard key != accountKey else { return }
        if loaded, dirty, !save(), let old = accountKey {
            unsaved[old] = state
            scheduleRetry()
        }
        accountKey = key
        state = State()
        loaded = false
        dirty = false
        if let key, let pending = unsaved.removeValue(forKey: key) {
            state = pending
            loaded = true
            save()
        }
        rotation = 0
        recoverIfNeeded()
    }

    private func owns(_ owner: ReadingStatsOwner) -> Bool {
        if case .account(let key) = owner { return key == accountKey }
        return true
    }

    /// Applies `change` to the partition that owns the write: the active one,
    /// or (a write that raced an account switch) that account's own file. A
    /// write made signed out is dropped. False when it could not be saved yet.
    @discardableResult
    private func mutate(_ owner: ReadingStatsOwner, _ change: (inout State) -> Void) -> Bool {
        if owns(owner) {
            load()
            change(&state)
            return save()
        }
        guard case .account(let key?) = owner else {
            logger.notice("Reading stats write dropped: made signed out")
            return true
        }
        var other = unsaved[key] ?? read(fileURL(key)) ?? State()
        change(&other)
        guard let url = fileURL(key) else { return true }
        do {
            try write(other, to: url)
            unsaved[key] = nil
            return true
        } catch {
            unsaved[key] = other
            scheduleRetry()
            logger.error("Reading stats for another account not saved; will retry")
            return false
        }
    }

    // MARK: - Context

    private func context(_ keys: Set<String>) async -> ReadingStatsContext? {
        await resolver?.readingStatsContext(fingerprintKeys: keys)
    }

    /// The links and tenant are this account's (not a partition being switched).
    private func isOwn(_ context: ReadingStatsContext) -> Bool {
        context.account == nil || accountKey == nil || context.account == accountKey
    }

    private func origin(_ context: ReadingStatsContext?, key: String) -> Origin? {
        guard let context, isOwn(context) else { return nil }
        return Origin(tenant: context.tenant, epoch: context.epoch, bookId: context.link(key).bookId)
    }

    enum Decision: Equatable { case keep, resend, drop }

    /// §24.4 / §9 for one queued item, written under `origin`, now that the
    /// sync context is `current` (whose first pull is done).
    static func decide(
        _ origin: Origin?, link: ReadingStatsBookLink, current: ReadingStatsContext,
        sha: String? = nil, tenantSnapshot: TenantSnapshot? = nil
    ) -> Decision {
        if link == .purged { return .drop }
        // Unknown, or written before the account's first pull: a local book.
        guard let origin, let tenant = origin.tenant else { return .keep }
        if tenant != current.tenant {
            // Never left this device: kept.
            guard origin.bookId != nil else { return .resend }
            // An old-tenant book: kept only if the completed snapshot had its
            // file. A copy added to the new tenant later does not bring it back.
            if let tenantSnapshot, tenantSnapshot.tenant == current.tenant, let sha {
                return tenantSnapshot.liveShas.contains(sha) ? .resend : .drop
            }
            return link.bookId != nil ? .resend : .drop
        }
        return origin.epoch == current.epoch ? .keep : .resend
    }

    private func decide(_ origin: Origin?, key: String, current: ReadingStatsContext) -> Decision {
        Self.decide(origin, link: current.link(key), current: current, sha: Self.sha(key),
                    tenantSnapshot: state.tenantSnapshot)
    }

    private static func retag(_ origin: Origin?, link: ReadingStatsBookLink, current: ReadingStatsContext, resent: Bool) -> Origin {
        Origin(tenant: current.tenant, epoch: current.epoch,
               bookId: link.bookId ?? (resent ? nil : origin?.bookId))
    }

    // MARK: - Sessions

    /// The open session's checkpoint. Its origin is taken when the session is
    /// first seen: a session belongs where it started.
    @discardableResult
    func saveCheckpoint(_ open: OpenReadingSession, owner: ReadingStatsOwner = .active) async -> Bool {
        var origin: Origin?
        if owns(owner) {
            load()
            if state.openSession?.id != open.id {
                origin = self.origin(await context([open.book.fingerprintKey]), key: open.book.fingerprintKey)
            }
        }
        return mutate(owner) { state in
            if state.openSession?.id != open.id { state.openOrigin = origin }
            state.openSession = open
        }
    }

    /// The session `open` ended; `closed` (if any) joins the push queue with
    /// the checkpoint's origin. False when it could not be saved yet (it stays
    /// in memory and is saved by the retry timer or the next change).
    @discardableResult
    func sessionEnded(_ open: OpenReadingSession, closed: ClosedReadingSession?, owner: ReadingStatsOwner = .active) async -> Bool {
        var origin: Origin?
        if let closed, owns(owner) {
            load()
            if state.openSession?.id == open.id {
                origin = state.openOrigin
            } else {
                origin = self.origin(await context([closed.fingerprintKey]), key: closed.fingerprintKey)
            }
        }
        let saved = mutate(owner) { state in
            if state.openSession?.id == open.id {
                origin = origin ?? state.openOrigin
                state.openSession = nil
                state.openOrigin = nil
            }
            if let closed { Self.append(closed, origin: origin, to: &state) }
        }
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
        let origin = state.openOrigin
        state.openSession = nil
        state.openOrigin = nil
        let closed = finalize(open)
        if let closed { Self.append(closed, origin: origin, to: &state) }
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
    var hasUnsavedChanges: Bool { dirty || !unsaved.isEmpty }

    private static func append(_ closed: ClosedReadingSession, origin: Origin?, to state: inout State) {
        guard !state.queue.contains(where: { $0.session.id == closed.id }) else { return }
        state.queue.append(QueuedSession(session: closed, origin: origin))
    }

    // MARK: - Status

    func statusInfo(fingerprintKey: String) async -> ReadingStatusInfo {
        let context = await context([fingerprintKey])
        load()
        return effective(fingerprintKey, bookId: bookId(context, fingerprintKey))
    }

    /// §24.3 / task: the first open of a book with no status (or `want`) starts
    /// a read: `reading`, today's start date, and no finish date (S2: a re-read
    /// overwrites the pair).
    @discardableResult
    func bookOpened(fingerprintKey: String, today: String, owner: ReadingStatsOwner = .active) async -> ReadingStatusInfo {
        guard let context = await editContext(fingerprintKey, owner: owner) else { return ReadingStatusInfo() }
        let bookId = bookId(context, fingerprintKey)
        let current = effective(fingerprintKey, bookId: bookId)
        guard current.status == nil || current.status == .want else { return current }
        var edit = startEdit(fingerprintKey, bookId: bookId, context: context)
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
    func setStatus(
        _ status: ReadingStatus?, fingerprintKey: String, today: String, owner: ReadingStatsOwner = .active,
        onlyFrom allowed: [ReadingStatus?]? = nil
    ) async -> ReadingStatusInfo {
        guard let context = await editContext(fingerprintKey, owner: owner) else { return ReadingStatusInfo() }
        let bookId = bookId(context, fingerprintKey)
        let current = effective(fingerprintKey, bookId: bookId)
        guard current.status != status else { return current }
        // Task 0197: a write the reader makes on its own never replaces a status
        // the user chose (finished, did not finish): checked here, in the same
        // step as the write, so a pick made a moment earlier wins.
        if let allowed, !allowed.contains(current.status) { return current }
        var edit = startEdit(fingerprintKey, bookId: bookId, context: context)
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

    /// The context for an edit, or nil when the write belongs to an account
    /// that is not active (checked again after the read: the account may switch
    /// while it waits). A pending edit written in another context is first
    /// brought to this one (§24.4 / §9, as a claim would).
    private func editContext(_ key: String, owner: ReadingStatsOwner) async -> ReadingStatsContext? {
        guard owns(owner) else {
            logger.notice("Reading status edit dropped: made in another account")
            return nil
        }
        let context = await context([key]) ?? ReadingStatsContext()
        guard owns(owner) else {
            logger.notice("Reading status edit dropped: the account changed")
            return nil
        }
        load()
        if isOwn(context), context.tenant != nil, var edit = state.edits[key] {
            let link = context.link(key)
            switch decide(edit.origin, key: key, current: context) {
            case .drop:
                state.edits[key] = nil
            case .resend:
                edit.resend(key)
                edit.origin = Self.retag(edit.origin, link: link, current: context, resent: true)
                state.edits[key] = edit
            case .keep:
                break
            }
        }
        return context
    }

    private func bookId(_ context: ReadingStatsContext?, _ key: String) -> String? {
        guard let context, isOwn(context) else { return nil }
        return context.link(key).bookId
    }

    private func startEdit(_ key: String, bookId: String?, context: ReadingStatsContext) -> StatusEdit {
        guard var edit = state.edits[key] else {
            var edit = StatusEdit()
            edit.baseRev = (bookId ?? state.bookIds[key]).flatMap { state.serverStates[$0]?.rev } ?? 0
            edit.origin = origin(context, key: key)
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

    // MARK: - Pull (§7.2, §9)

    /// Feed rows, applied before the sync store commits the page's cursor.
    /// Throws when they cannot be saved, so the cursor does not move past them.
    /// Rows from another tenant replace the ones held. Rows from another epoch
    /// of the same tenant (an account back after its server was restored) set
    /// the held ones aside as a baseline: `feedCompleted()` re-sends what the
    /// pull did not bring back (§9), as an epoch snapshot would.
    func applyFeed(_ rows: [ReadingStatsBookStateRow], context: ReadingStatsServerContext? = nil) throws {
        load()
        var changed = false
        if let context, state.serverContext != context {
            if let held = state.serverContext {
                if held.tenant == context.tenant, state.baseline == nil, !state.serverStates.isEmpty {
                    state.baseline = Baseline(serverStates: state.serverStates, bookIds: state.bookIds)
                }
                state.serverStates = [:]
                state.bookIds = [:]
            }
            state.serverContext = context
            changed = true
        }
        guard !rows.isEmpty || changed else { return }
        if state.baseline != nil { state.baseline?.seen.formUnion(rows.map(\.bookId)) }
        for row in rows { apply(row) }
        try saveOrThrow()
    }

    /// The pull reached the end of the feed. A baseline set aside by
    /// `applyFeed` is reconciled now: rows the server no longer has (and holds
    /// no tombstone for) are re-sent with all their fields.
    func feedCompleted() async throws {
        load()
        guard let baseline = state.baseline else { return }
        let rebuilt = await rebuildLost(baseline.serverStates, learnt: baseline.bookIds, seen: baseline.seen)
        state.baseline = nil
        try saveOrThrow()
        if rebuilt > 0 {
            logger.notice("Reading stats (account back after a restore): \(rebuilt, privacy: .public) statuses the server lost are re-sent")
        }
    }

    /// A completed §9 full resync, before the sync store applies it. `rows` are
    /// the snapshot's `book_state` rows, tombstones included; `books` its books.
    ///
    /// - The pulled rows are replaced.
    /// - `epochChanged`: every queued session and status edit is re-made now
    ///   (fresh op id, `book: {sha256}`, status at `base_rev` 0), whatever the
    ///   epoch string says (§9 also detects a restore by `rev > head_rev`);
    ///   those on books purged in the snapshot are dropped. The acknowledged
    ///   rows the restored server no longer has (and holds no tombstone for)
    ///   are re-sent with all their fields.
    /// - `tenantChanged`: the new tenant's live files are recorded, so an item
    ///   on an old-tenant book is judged against this snapshot at every later
    ///   claim (§24.4), even if a copy is linked later.
    ///
    /// Throws when the result cannot be saved, so the resync is not committed.
    func applySnapshot(
        _ rows: [ReadingStatsBookStateRow], books: [ShpindexBookRecord] = [], recovery: ReadingStatsRecovery,
        context: ReadingStatsServerContext? = nil
    ) async throws {
        load()
        if recovery == .epochChanged {
            let seen = Set(rows.map(\.bookId))
            let rebuilt = await rebuildLost(state.serverStates, learnt: state.bookIds, seen: seen)
            let purged = Set(books.filter(\.purged).compactMap { $0.fileSha256?.lowercased() })
            let made = remakeAll(dropping: purged, context: context)
            logger.notice("Reading stats resync (epoch): \(made, privacy: .public) ops re-made, \(rebuilt, privacy: .public) lost statuses re-sent")
        }
        if recovery == .tenantChanged {
            let live = books.filter { !$0.purged }.compactMap { $0.fileSha256?.lowercased() }.filter { !$0.isEmpty }
            state.tenantSnapshot = TenantSnapshot(tenant: context?.tenant, liveShas: Set(live))
        }
        state.serverStates = [:]
        state.baseline = nil
        if recovery != .pruned { state.bookIds = [:] }
        for row in rows { apply(row) }
        if let context { state.serverContext = context }
        try saveOrThrow()
    }

    /// §9 epoch recovery for everything queued: a new op by sha256 (status at
    /// `base_rev` 0), tagged with the new epoch; dropped when purged.
    private func remakeAll(dropping purgedShas: Set<String>, context: ReadingStatsServerContext?) -> Int {
        func isPurged(_ key: String) -> Bool { Self.sha(key).map(purgedShas.contains) ?? false }
        func retagged(_ origin: Origin?) -> Origin? {
            guard let context else { return origin }
            return Origin(tenant: context.tenant, epoch: context.epoch, bookId: origin?.bookId)
        }
        state.queue.removeAll { isPurged($0.session.fingerprintKey) }
        for index in state.queue.indices {
            var entry = state.queue[index]
            entry.opId = UUID()
            entry.ref = Self.shaRef(entry.session.fingerprintKey)
            entry.origin = retagged(entry.origin)
            state.queue[index] = entry
        }
        for key in Array(state.edits.keys) {
            guard var edit = state.edits[key], !isPurged(key) else {
                state.edits[key] = nil
                continue
            }
            edit.resend(key)
            edit.origin = retagged(edit.origin)
            state.edits[key] = edit
        }
        return state.queue.count + state.edits.count
    }

    /// §9: rows in `held` the server no longer has and holds no tombstone for
    /// become status edits carrying all their fields, by sha256 at `base_rev` 0.
    private func rebuildLost(_ held: [String: ServerState], learnt: [String: String], seen: Set<String>) async -> Int {
        let byBook = Dictionary(learnt.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        var keyForBook: [String: String] = [:]
        for bookId in held.keys where !seen.contains(bookId) {
            if let key = byBook[bookId] {
                keyForBook[bookId] = key
            } else if let key = await resolver?.readingStatsFingerprintKey(bookId: bookId) {
                keyForBook[bookId] = key
            }
        }
        load()
        var rebuilt = 0
        for (bookId, server) in held where !seen.contains(bookId) {
            guard let key = keyForBook[bookId],
                  server.status != nil || server.startedAt != nil || server.finishedAt != nil else { continue }
            var edit = state.edits[key] ?? StatusEdit()
            edit.resend(key)
            edit.origin = nil
            if !edit.changed.contains(.status) { edit.set(.status, status: server.status) }
            if !edit.changed.contains(.startedAt) { edit.set(.startedAt, date: server.startedAt) }
            if !edit.changed.contains(.finishedAt) { edit.set(.finishedAt, date: server.finishedAt) }
            state.edits[key] = edit
            rebuilt += 1
        }
        return rebuilt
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

    /// Builds the ops for the next push request: pending status edits, then
    /// queued sessions round robin, skipping `attempted` (already sent in this
    /// sync cycle). Each item is first judged against the current sync context
    /// (see the file header). An op is frozen when first claimed. Nothing is
    /// claimed before the account's first pull, or while the sync store holds
    /// another account.
    func claimPushOps(excluding attempted: Set<ReadingStatsPushOp.Target> = []) async -> [ReadingStatsPushOp] {
        load()
        let keys = Set(state.edits.keys).union(state.queue.map(\.session.fingerprintKey))
        guard !keys.isEmpty, let current = await context(keys), isOwn(current), current.tenant != nil else {
            return []
        }
        load()
        reconcile(current)

        var ops: [ReadingStatsPushOp] = []
        for key in state.edits.keys.sorted() where ops.count < Self.maxOpsPerPush {
            guard current.links[key] != nil, !attempted.contains(.status(fingerprintKey: key)),
                  var edit = state.edits[key] else { continue }
            if edit.ref == nil { edit.ref = bookRef(key, link: current.link(key)) }
            guard let ref = edit.ref else { continue }
            edit.sent = true
            state.edits[key] = edit
            ops.append(ReadingStatsPushOp(
                opId: edit.opId, target: .status(fingerprintKey: key), bookId: ref.bookId,
                json: Self.statusOp(edit, ref: ref)
            ))
        }

        let count = state.queue.count
        if count > 0 {
            let start = rotation % count
            var scanned = 0
            for offset in 0..<count where ops.count < Self.maxOpsPerPush {
                scanned = offset + 1
                let index = (start + offset) % count
                var entry = state.queue[index]
                let key = entry.session.fingerprintKey
                guard current.links[key] != nil, !attempted.contains(.session(entry.session.id)) else { continue }
                if entry.ref == nil { entry.ref = bookRef(key, link: current.link(key)) }
                guard let ref = entry.ref else { continue }
                let opId = entry.opId ?? UUID()
                entry.opId = opId
                state.queue[index] = entry
                ops.append(ReadingStatsPushOp(
                    opId: opId, target: .session(entry.session.id), bookId: ref.bookId,
                    json: Self.sessionOp(entry.session, opId: opId, ref: ref)
                ))
            }
            rotation = (start + scanned) % count
        }
        save()
        return ops
    }

    /// Judges every item whose link was read against `current`: drops those
    /// §24.4 / §9 discard, re-makes those written in another epoch or tenant.
    private func reconcile(_ current: ReadingStatsContext) {
        var droppedSessions: [UUID] = []
        var resent = 0
        for index in state.queue.indices {
            var entry = state.queue[index]
            let key = entry.session.fingerprintKey
            guard current.links[key] != nil else { continue }
            let link = current.link(key)
            switch decide(entry.origin, key: key, current: current) {
            case .drop:
                droppedSessions.append(entry.session.id)
                continue
            case .resend:
                entry.opId = UUID()
                entry.ref = Self.shaRef(key)
                entry.origin = Self.retag(entry.origin, link: link, current: current, resent: true)
                resent += 1
            case .keep:
                entry.origin = Self.retag(entry.origin, link: link, current: current, resent: false)
            }
            state.queue[index] = entry
        }
        if !droppedSessions.isEmpty {
            let dropped = Set(droppedSessions)
            state.queue.removeAll { dropped.contains($0.session.id) }
            for id in droppedSessions {
                logger.notice("Reading session \(id.uuidString.lowercased(), privacy: .public) dropped: its book was purged or left with the old tenant")
            }
        }
        var droppedEdits = 0
        for key in Array(state.edits.keys) {
            guard current.links[key] != nil, var edit = state.edits[key] else { continue }
            let link = current.link(key)
            switch decide(edit.origin, key: key, current: current) {
            case .drop:
                state.edits[key] = nil
                droppedEdits += 1
                continue
            case .resend:
                edit.resend(key)
                edit.origin = Self.retag(edit.origin, link: link, current: current, resent: true)
                resent += 1
            case .keep:
                edit.origin = Self.retag(edit.origin, link: link, current: current, resent: false)
            }
            state.edits[key] = edit
        }
        if !droppedSessions.isEmpty || droppedEdits > 0 || resent > 0 {
            logger.notice("Reading stats reconciled: \(resent, privacy: .public) re-sent with fresh op ids, \(droppedSessions.count, privacy: .public) sessions and \(droppedEdits, privacy: .public) status edits dropped")
        }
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

    fileprivate static func shaRef(_ key: String) -> BookRef? {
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
            if index < rotation { rotation -= 1 }
            logger.notice("Reading session pushed: \(id.uuidString.lowercased(), privacy: .public), book \(entry.session.fingerprintKey, privacy: .public), duration \(entry.session.durationSeconds, privacy: .public) s, progression \(entry.session.startProgression, privacy: .public) -> \(entry.session.endProgression, privacy: .public)")
        case .dropped(let reason):
            state.queue.remove(at: index)
            if index < rotation { rotation -= 1 }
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
        if let read = read(fileURL(accountKey)) { state = read }
    }

    /// The partition at `url`; nil when there is none. An unreadable file is
    /// moved aside (never overwritten) and reads as empty.
    private func read(_ url: URL?) -> State? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
        } catch {
            let aside = url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: aside)
            logger.error("Reading stats file unreadable; moved aside, starting empty")
            return nil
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
        guard let url = fileURL(accountKey) else {
            dirty = false
            return
        }
        do {
            try write(state, to: url)
            dirty = false
        } catch {
            dirty = true
            scheduleRetry()
            logger.error("Reading stats file not saved; will retry")
            throw error
        }
    }

    /// Saves what failed to save, after a growing delay, until it all is.
    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delay = retryDelay * (1 << min(retryAttempt, 6))
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            await self?.retryWrites()
        }
    }

    private func retryWrites() {
        retryTask = nil
        retryAttempt += 1
        if dirty, loaded { save() }
        for (key, pending) in unsaved {
            guard let url = fileURL(key) else {
                unsaved[key] = nil
                continue
            }
            if (try? write(pending, to: url)) != nil { unsaved[key] = nil }
        }
        if (dirty && loaded) || !unsaved.isEmpty {
            scheduleRetry()
        } else {
            retryAttempt = 0
            logger.notice("Reading stats saved after a retry")
        }
    }

    private func write(_ state: State, to url: URL) throws {
        let data = try JSONEncoder().encode(state)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let temp = url.appendingPathExtension("tmp")
        try data.write(to: temp)
        Self.flush(path: temp.path)
        guard rename(temp.path, url.path) == 0 else { throw ReadingStatsStoreError.notSaved }
        Self.flush(path: url.deletingLastPathComponent().path)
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

    /// §9 / §24.4: goes again as a new op, by sha256, at `base_rev` 0.
    mutating func resend(_ key: String) {
        opId = UUID()
        sent = false
        baseRev = 0
        ref = ReadingStatsStore.shaRef(key)
    }
}
