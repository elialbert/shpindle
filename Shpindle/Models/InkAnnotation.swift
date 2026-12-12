// Purpose: SwiftData `@Model` entities for translucent highlighter ink annotations,
// read-only teammate ink cache, durable push outbox, synced book membership, and
// sync cursor/epoch/tenant state (SchemaV12, task 0023 §4).
//
// Key decisions:
// - Additive entities with no relationships mutated on `Book` so V11 → V12 is a
//   purely additive lightweight migration with zero legacy-model churn.
// - `TeammateInkAnnotation` uses `compositeKey = "\(userId):\(annotationId)"`
//   as `@Attribute(.unique)` per sync-protocol.md §7.4 so colliding UUIDs across
//   teammates (or caller + teammate) never overwrite each other.
// - Structured payloads (`locator`, `strokes`, `layout`) are stored as compact
//   UTF-8 JSON `Data` columns for lossless wire round-trip and SwiftData safety.
//
// @coordinates-with: SchemaV12.swift, InkRecords.swift, PersistenceActor+Ink.swift

import Foundation
import SwiftData

/// Caller's own persisted `kind: "ink"` annotation (SchemaV12).
@Model
final class InkAnnotation {
    @Attribute(.unique) var annotationId: UUID
    /// Server `book_id` UUID when synced, or local book identifier before first sync.
    var bookId: String
    /// Local `DocumentFingerprint.canonicalKey` for fast reader lookup.
    var bookFingerprintKey: String
    /// 64-char hex SHA-256 of the book file (for `file_sha256` and `book: {sha256}` push).
    var fileSha256: String?
    /// Compact UTF-8 JSON encoding of `InkLocator`.
    var locatorData: Data
    /// Palette name (`"yellow"`, `"green"`, etc.) or legacy hex.
    var color: String
    var opacity: Double
    var width: Double
    /// Compact UTF-8 JSON encoding of `[InkStroke]` (`[[x0,y0,...]]`).
    var strokesData: Data
    /// Compact UTF-8 JSON encoding of `InkLayout`.
    var layoutData: Data
    /// Optional opaque client_data JSON bytes.
    var clientData: Data?
    /// Server revision (`0` if never synced).
    var rev: Int64
    /// Highest server revision observed from pulls/snapshots/push results, tracked
    /// separately from local pending edits so echoes never clobber unsynced local state.
    var serverBaselineRev: Int64 = 0
    /// Whether the latest observed server baseline is a tombstone.
    var serverBaselineDeleted: Bool = false
    /// Whether this row has ever been synced with a shpindex server.
    /// Persisted separately from `rev`/`serverBaselineRev` so epoch rebases
    /// that reset revisions to 0 never erase tenant-eviction provenance.
    var hasSynced: Bool = false
    /// Tenant ID this row was last synced with, if known (preserved across
    /// same-tenant epoch rebases; updated when observed/applied on a tenant).
    var syncedTenantId: String? = nil
    /// Local tombstone flag (`true` once deleted).
    @Attribute(originalName: "deleted") var tombstoned: Bool
    var clientCreatedAt: Date
    var createdAt: Date
    var updatedAt: Date

    init(
        annotationId: UUID = UUID(),
        bookId: String,
        bookFingerprintKey: String,
        fileSha256: String? = nil,
        locatorData: Data,
        color: String = InkHighlightColor.yellow.rawValue,
        opacity: Double = InkConstants.defaultOpacity,
        width: Double = InkConstants.defaultNormalizedWidth,
        strokesData: Data,
        layoutData: Data,
        clientData: Data? = nil,
        rev: Int64 = 0,
        serverBaselineRev: Int64? = nil,
        serverBaselineDeleted: Bool = false,
        hasSynced: Bool? = nil,
        syncedTenantId: String? = nil,
        tombstoned: Bool = false,
        clientCreatedAt: Date = Date(),
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        let resolvedBaselineRev = serverBaselineRev ?? rev
        let normalizedTenantId = syncedTenantId.flatMap { $0.isEmpty ? nil : $0 }
        self.annotationId = annotationId
        self.bookId = bookId
        self.bookFingerprintKey = bookFingerprintKey
        self.fileSha256 = fileSha256
        self.locatorData = locatorData
        self.color = color
        self.opacity = opacity
        self.width = width
        self.strokesData = strokesData
        self.layoutData = layoutData
        self.clientData = clientData
        self.rev = rev
        self.serverBaselineRev = resolvedBaselineRev
        self.serverBaselineDeleted = serverBaselineDeleted
        self.hasSynced = hasSynced ?? (rev > 0 || resolvedBaselineRev > 0 || normalizedTenantId != nil)
        self.syncedTenantId = normalizedTenantId
        self.tombstoned = tombstoned
        self.clientCreatedAt = clientCreatedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

extension InkAnnotation {
    /// True if this row has ever been synced with a server, even when an epoch
    /// rebase has reset its `rev` and `serverBaselineRev` to 0.
    var hasSyncedProvenance: Bool {
        hasSynced || syncedTenantId != nil || rev > 0 || serverBaselineRev > 0
    }
}

/// Strictly read-only cached teammate `ink` annotation keyed by `(userId, annotationId)` (§7.4).
@Model
final class TeammateInkAnnotation {
    /// Composite unique key: `"\(userId):\(annotationId.uuidString.lowercased())"`.
    @Attribute(.unique) var compositeKey: String
    var userId: String
    var annotationId: UUID
    var bookId: String
    var bookFingerprintKey: String?
    var fileSha256: String?
    var locatorData: Data
    var color: String
    var opacity: Double
    var width: Double
    var strokesData: Data
    var layoutData: Data
    var rev: Int64
    var clientCreatedAt: Date?
    var createdAt: Date?
    var updatedAt: Date?

    static func makeCompositeKey(userId: String, annotationId: UUID) -> String {
        "\(userId):\(annotationId.uuidString.lowercased())"
    }

    init(
        userId: String,
        annotationId: UUID,
        bookId: String,
        bookFingerprintKey: String? = nil,
        fileSha256: String? = nil,
        locatorData: Data,
        color: String,
        opacity: Double,
        width: Double,
        strokesData: Data,
        layoutData: Data,
        rev: Int64,
        clientCreatedAt: Date? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.compositeKey = Self.makeCompositeKey(userId: userId, annotationId: annotationId)
        self.userId = userId
        self.annotationId = annotationId
        self.bookId = bookId
        self.bookFingerprintKey = bookFingerprintKey
        self.fileSha256 = fileSha256
        self.locatorData = locatorData
        self.color = color
        self.opacity = opacity
        self.width = width
        self.strokesData = strokesData
        self.layoutData = layoutData
        self.rev = rev
        self.clientCreatedAt = clientCreatedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Durable push outbox entry for `annotation/upsert` and `annotation/delete` ink ops (§7.3).
@Model
final class InkSyncOutboxEntry {
    @Attribute(.unique) var opId: UUID
    var annotationId: UUID
    var bookId: String?
    var bookFingerprintKey: String
    var fileSha256: String?
    /// `"upsert"` or `"delete"`.
    var action: String
    var baseRev: Int64
    /// Encoded `InkOutboxUpsertPayload` JSON for `"upsert"`, `nil` for `"delete"`.
    var payloadData: Data?
    var createdAt: Date
    var sequence: Int64

    init(
        opId: UUID = UUID(),
        annotationId: UUID,
        bookId: String?,
        bookFingerprintKey: String,
        fileSha256: String?,
        action: String,
        baseRev: Int64,
        payloadData: Data?,
        createdAt: Date = Date(),
        sequence: Int64
    ) {
        self.opId = opId
        self.annotationId = annotationId
        self.bookId = bookId
        self.bookFingerprintKey = bookFingerprintKey
        self.fileSha256 = fileSha256
        self.action = action
        self.baseRev = baseRev
        self.payloadData = payloadData
        self.createdAt = createdAt
        self.sequence = sequence
    }
}

/// Tracks books synced from the current shpindex tenant so tenant-change
/// reconciliation (§9) knows which books and pending ops belong to an evicted
/// old tenant vs. never-synced local-only imports.
@Model
final class ShpindexSyncedBook {
    @Attribute(.unique) var bookId: String
    var fingerprintKey: String?
    var fileSha256: String?
    var rev: Int64
    var removed: Bool
    var purged: Bool

    init(
        bookId: String,
        fingerprintKey: String? = nil,
        fileSha256: String? = nil,
        rev: Int64,
        removed: Bool = false,
        purged: Bool = false
    ) {
        self.bookId = bookId
        self.fingerprintKey = fingerprintKey
        self.fileSha256 = fileSha256
        self.rev = rev
        self.removed = removed
        self.purged = purged
    }
}

/// Singleton persisted sync cursor, epoch, and tenant_id state (§7.2, §7.4).
/// `syncCursor`, `syncEpoch`, and `tenantId` are always updated in the same
/// local SwiftData transaction per §7.2.
@Model
final class InkSyncState {
    @Attribute(.unique) var stateKey: String
    var syncCursor: String?
    var syncEpoch: String?
    var tenantId: String?
    var teamCursor: String?
    var headRev: Int64
    var teamHeadRev: Int64

    static let defaultKey = "default"

    init(
        stateKey: String = InkSyncState.defaultKey,
        syncCursor: String? = nil,
        syncEpoch: String? = nil,
        tenantId: String? = nil,
        teamCursor: String? = nil,
        headRev: Int64 = 0,
        teamHeadRev: Int64 = 0
    ) {
        self.stateKey = stateKey
        self.syncCursor = syncCursor
        self.syncEpoch = syncEpoch
        self.tenantId = tenantId
        self.teamCursor = teamCursor
        self.headRev = headRev
        self.teamHeadRev = teamHeadRev
    }
}
