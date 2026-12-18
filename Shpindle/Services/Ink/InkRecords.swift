// Purpose: Sendable value-type DTOs crossing the `PersistenceActor` boundary
// for caller ink annotations, read-only teammate ink annotations, durable sync
// outbox ops, synced book membership, and cursor/epoch/tenant state (task 0023).
//
// @coordinates-with: InkAnnotation.swift, InkModels.swift,
//   PersistenceActor+Ink.swift, ShpindexInkSyncClient.swift

import Foundation

/// Value-type snapshot of a caller-owned `InkAnnotation`.
struct InkAnnotationRecord: Equatable, Hashable, Sendable, Identifiable {
    let id: UUID
    let bookId: String
    let bookFingerprintKey: String
    let fileSha256: String?
    let locator: InkLocator
    let color: String
    let opacity: Double
    let width: Double
    let strokes: [InkStroke]
    let layout: InkLayout
    let clientData: Data?
    let rev: Int64
    let serverBaselineRev: Int64
    let serverBaselineDeleted: Bool
    let hasSynced: Bool
    let syncedTenantId: String?
    let deleted: Bool
    let clientCreatedAt: Date
    let createdAt: Date
    let updatedAt: Date

    init(
        id: UUID,
        bookId: String,
        bookFingerprintKey: String,
        fileSha256: String?,
        locator: InkLocator,
        color: String,
        opacity: Double,
        width: Double,
        strokes: [InkStroke],
        layout: InkLayout,
        clientData: Data?,
        rev: Int64,
        serverBaselineRev: Int64? = nil,
        serverBaselineDeleted: Bool = false,
        hasSynced: Bool? = nil,
        syncedTenantId: String? = nil,
        deleted: Bool,
        clientCreatedAt: Date,
        createdAt: Date,
        updatedAt: Date
    ) {
        let resolvedBaselineRev = serverBaselineRev ?? rev
        let normalizedTenantId = syncedTenantId.flatMap { $0.isEmpty ? nil : $0 }
        self.id = id
        self.bookId = bookId
        self.bookFingerprintKey = bookFingerprintKey
        self.fileSha256 = fileSha256
        self.locator = locator
        self.color = color
        self.opacity = opacity
        self.width = width
        self.strokes = strokes
        self.layout = layout
        self.clientData = clientData
        self.rev = rev
        self.serverBaselineRev = resolvedBaselineRev
        self.serverBaselineDeleted = serverBaselineDeleted
        self.hasSynced = hasSynced ?? (rev > 0 || resolvedBaselineRev > 0 || normalizedTenantId != nil)
        self.syncedTenantId = normalizedTenantId
        self.deleted = deleted
        self.clientCreatedAt = clientCreatedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var totalPoints: Int {
        InkPayloadValidator.totalPoints(in: strokes)
    }
}

/// Value-type snapshot of a strictly read-only teammate `InkAnnotation` keyed by `(userId, id)`.
struct TeammateInkAnnotationRecord: Equatable, Hashable, Sendable, Identifiable {
    let userId: String
    let annotationId: UUID
    let bookId: String
    let bookFingerprintKey: String?
    let fileSha256: String?
    let locator: InkLocator
    let color: String
    let opacity: Double
    let width: Double
    let strokes: [InkStroke]
    let layout: InkLayout
    let rev: Int64
    let clientCreatedAt: Date?
    let createdAt: Date?
    let updatedAt: Date?

    var id: String {
        TeammateInkAnnotation.makeCompositeKey(userId: userId, annotationId: annotationId)
    }
}

/// Payload stored inside an `InkOutboxOpRecord` for `annotation/upsert`.
struct InkOutboxUpsertPayload: Equatable, Sendable, Codable {
    let locator: InkLocator
    let color: String
    let opacity: Double
    let width: Double
    let strokes: [InkStroke]
    let layout: InkLayout
    let fileSha256: String?
    let clientData: Data?
    let clientCreatedAt: Date
}

enum InkOutboxAction: String, Sendable, Codable, Equatable {
    case upsert
    case delete
}

/// Value-type snapshot of a queued shpindex ink push operation.
struct InkOutboxOpRecord: Equatable, Sendable, Identifiable {
    let opId: UUID
    let annotationId: UUID
    let bookId: String?
    let bookFingerprintKey: String
    let fileSha256: String?
    let action: InkOutboxAction
    let baseRev: Int64
    let payload: InkOutboxUpsertPayload?
    let createdAt: Date
    let sequence: Int64

    var id: UUID { opId }
}

/// Value-type snapshot of a synced book known to belong to the current tenant.
struct ShpindexBookRecord: Equatable, Sendable {
    let bookId: String
    let fingerprintKey: String?
    let fileSha256: String?
    let rev: Int64
    let removed: Bool
    let purged: Bool
    /// Only if the server sends one; the own feed usually carries no title (task 0219).
    var title: String? = nil
    /// Who added the book (booksync 0048, `added_by`); nil when the server sends none (task 0222).
    var addedBy: ShpindexBookAdder? = nil
}

/// The user who added a shared book, as the own feed names them (task 0222).
struct ShpindexBookAdder: Equatable, Sendable {
    let userId: String
    let username: String?
}

/// Value-type snapshot of persisted sync cursor, epoch, and tenant state.
struct InkSyncCursorState: Equatable, Sendable {
    let syncCursor: String?
    let syncEpoch: String?
    let tenantId: String?
    let teamCursor: String?
    let headRev: Int64
    let teamHeadRev: Int64
    /// Whose state this is (`account:<key>`); tells a first sync of one account from another's (task 0219).
    var ownerKey: String? = nil
}

/// Staged delta pulled from `GET /v1/sync/changes`.
struct InkPullChangeBatch: Sendable {
    let books: [ShpindexBookRecord]
    let inkUpserts: [InkAnnotationRecord]
    let annotationTombstones: [(id: UUID, bookId: String?, rev: Int64)]
    let cursor: String
    let epoch: String
    let tenantId: String
    let headRev: Int64
    /// Own-feed `position` rows (task 92).
    var positions: [ShpindexPulledPosition] = []
    /// Own-feed highlight, note and bookmark rows plus annotation tombstones (task 0095).
    var annotations: [ShpindexPulledAnnotation] = []
    /// Ids of live annotation rows the server sent that failed to parse. A sweep must
    /// treat them as seen, never as absent (task 0098).
    var unparsedAnnotationIds: Set<UUID> = []
    /// Own-feed `pref` rows (task 0111, §23.7).
    var prefs: [ShpindexPulledPref] = []
    /// Own-feed `book_state` rows (task 0180, §24.3).
    var bookStates: [ReadingStatsBookStateRow] = []
    /// True for an incremental pull on a device that already has a cursor. A first sync,
    /// snapshot or recovery sets baseline silently: no update-center entries (task 0219).
    var recordsUpdates = false
    /// This device's server id, to drop its own position echoes (task 0219).
    var ownDeviceId: String?
    /// The signed-in user's id, to leave out books they added themselves (task 0222).
    var ownUserId: String?
}

/// Ordered event from `GET /v1/team/changes` so within-page ordering
/// (e.g. upsert followed by visibility eviction) is preserved faithfully (§7.4).
enum TeamInkChangeEvent: Sendable, Equatable {
    case upsert(TeammateInkAnnotationRecord)
    case deleteAnnotation(userId: String, annotationId: UUID)
    case evictMember(userId: String)
}

/// Staged delta pulled from `GET /v1/team/changes`.
struct TeamInkChangeBatch: Sendable {
    let events: [TeamInkChangeEvent]
    let cursor: String
    let headRev: Int64
    /// New teammate highlights and notes the page announced (task 0236). They are never
    /// stored (the reader fetches those per book); they only feed the update center.
    var noteSignals: [TeamNoteSignal] = []
    /// Teammate display names by lowercased user id, for the update-center wording.
    var memberNames: [String: String] = [:]
    /// True for an incremental pull after the first team sync; the first pull, a snapshot
    /// or a recovery baselines silently (task 0236).
    var recordsUpdates = false
}

/// One new teammate highlight or note seen in the team feed (task 0236).
struct TeamNoteSignal: Sendable, Equatable {
    enum Kind: String, Sendable { case highlight, note }

    /// Lowercased server user id of the author.
    let userId: String
    let bookId: String
    let kind: Kind
    /// The annotation as a `team/annotations` wire row (id, user_id, kind, locator, note...),
    /// kept so the update row can list it behind the spoiler split. Nil when oversized.
    var row: Data? = nil
    /// The annotation's server id; an id announced once is never announced again.
    var annotationId: String? = nil
}

/// Protocol for actor-isolated ink annotation persistence and sync storage.
protocol InkPersisting: Sendable {
    // Caller ink CRUD (used by the drawing UI + tests)
    func fetchLiveInkAnnotations(
        bookFingerprintKey: String,
        bookId: String?,
        fileSha256: String?
    ) async throws -> [InkAnnotationRecord]
    func fetchAllInkAnnotations(includeDeleted: Bool) async throws -> [InkAnnotationRecord]
    func fetchInkAnnotation(id: UUID) async throws -> InkAnnotationRecord?
    func saveLocalInkUpsert(_ record: InkAnnotationRecord) async throws -> InkOutboxOpRecord
    func saveLocalInkDelete(
        annotationId: UUID,
        bookFingerprintKey: String,
        bookId: String?,
        fileSha256: String?
    ) async throws -> InkOutboxOpRecord?

    // Teammate read-only ink cache
    func fetchTeammateInkAnnotations(
        bookFingerprintKey: String?,
        bookId: String?,
        fileSha256: String?
    ) async throws -> [TeammateInkAnnotationRecord]
    func fetchAllTeammateInkAnnotations() async throws -> [TeammateInkAnnotationRecord]

    // Outbox & cursor state
    func fetchPendingInkOutboxOps() async throws -> [InkOutboxOpRecord]
    func fetchInkSyncState() async throws -> InkSyncCursorState
    func fetchSyncedBooks() async throws -> [ShpindexBookRecord]
    func upsertSyncedBooks(_ books: [ShpindexBookRecord]) async throws

    // Push result application
    func applyPushApplied(opId: UUID, annotationId: UUID, newRev: Int64, resolvedBookId: String?) async throws
    func applyPushAdoptEntity(opId: UUID, entity: InkAnnotationRecord) async throws
    func applyPushGone(opId: UUID, annotationId: UUID) async throws
    func clearRejectedOutboxOp(opId: UUID) async throws

    // Incremental pull application
    func applyIncrementalSyncPull(_ batch: InkPullChangeBatch) async throws
    func applyIncrementalTeamPull(_ batch: TeamInkChangeBatch) async throws

    // Full snapshot reconciliations (§7.4, §9)
    func replaceTeammateInkSnapshot(
        records: [TeammateInkAnnotationRecord],
        cursor: String,
        headRev: Int64
    ) async throws
    func applyPrunedSnapshotResync(_ batch: InkPullChangeBatch) async throws
    func applyEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws
    func applyTenantChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws
    func applyTenantAndEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws
}
