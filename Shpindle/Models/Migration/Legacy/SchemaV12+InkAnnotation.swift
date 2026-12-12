// Frozen persisted types for SchemaV12. Preserve their store shape.

import Foundation
import SwiftData

extension SchemaV12 {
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
        var deleted: Bool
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
            deleted: Bool = false,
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
            self.deleted = deleted
            self.clientCreatedAt = clientCreatedAt
            self.createdAt = createdAt
            self.updatedAt = updatedAt
        }
    }
}
