// Purpose: Per-annotation sync state for highlights, notes and bookmarks synced
// with Shpindex (task 0095, booksync §5, §7.3, §8, §9, §16.1–§16.4).
//
// Key decisions:
// - One row per annotation, keyed by its UUID. The local id IS the server id:
//   local creates push their own UUID, pulled rows are stored under theirs, so
//   the mapping is stable and re-pulls never duplicate.
// - The local Highlight/AnnotationNote/Bookmark row holds the values. This row
//   holds the server baseline (rev, deleted, last server payload) and what still
//   has to be pushed: dirty field names, a pending delete, and at most one sent
//   op. A sent op's body is frozen and resent unchanged (§16.2); later edits
//   collect in `dirtyFields` and go in the next op.
// - `serverData` is the server copy of the row, so a row whose book is not on
//   this device yet (or was removed and downloaded again) is created when the
//   book arrives.

import Foundation
import SwiftData

@Model
final class ShpindexAnnotationState {
    @Attribute(.unique) var annotationId: UUID
    /// `highlight`, `note` or `bookmark`.
    var kind: String
    var bookFingerprintKey: String
    var fileSha256: String?
    /// Server `book_id` once known (from a pull or a push result).
    var serverBookId: String?

    // Server baseline.
    var serverRev: Int64 = 0
    var serverDeleted: Bool = false
    /// The server copy of the row: the last pulled payload, or our last applied push.
    var serverData: Data?

    // Local changes not yet sent: comma-separated wire field names, or "*" for a full create.
    var dirtyFields: String = ""
    var pendingDelete: Bool = false

    // The op in flight (sent, result not yet recorded). Resent unchanged until decided.
    var inflightOpId: UUID?
    var inflightBody: Data?
    var inflightFields: String = ""

    var createdAt: Date = Date()

    init(annotationId: UUID, kind: String, bookFingerprintKey: String, fileSha256: String?) {
        self.annotationId = annotationId
        self.kind = kind
        self.bookFingerprintKey = bookFingerprintKey
        self.fileSha256 = fileSha256
        self.createdAt = Date()
    }
}

/// Records that this device swept its pre-existing highlights, notes and bookmarks
/// into the sync queue for one account (task 0095 backfill). One row per account.
@Model
final class ShpindexAnnotationBackfill {
    @Attribute(.unique) var accountKey: String
    var completedAt: Date
    var queued: Int

    init(accountKey: String, completedAt: Date = Date(), queued: Int) {
        self.accountKey = accountKey
        self.completedAt = completedAt
        self.queued = queued
    }
}
