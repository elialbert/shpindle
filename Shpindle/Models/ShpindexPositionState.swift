// Purpose: Per-book reading-position sync state for Shpindex (task 92, booksync
// §6, §8, §16.5–§16.6). One row per server `book_id` holds the server baseline
// (last pulled or acknowledged position) and at most one pending `position/set`
// op. A sent op is never edited (§16.2): a newer local position mints a new op id.

import Foundation
import SwiftData

@Model
final class ShpindexPositionState {
    @Attribute(.unique) var bookId: String

    // Server baseline (§7.2 `position` row or an `applied` push result).
    var serverRev: Int64 = 0
    var serverLocatorData: Data?
    var serverTotalProgression: Double?
    var serverFileSha256: String?
    var serverClientTime: Date?
    var serverUpdatedAt: Date?
    var serverDeviceName: String?
    var serverDeleted: Bool = false

    // Pending `position/set` op, if any.
    var pendingOpId: UUID?
    var pendingLocatorData: Data?
    var pendingFileSha256: String?
    var pendingClientTime: Date?
    var pendingBaseRev: Int64 = 0
    var pendingSent: Bool = false

    /// Rev of a server position from another device that was not adopted because a
    /// local op was pending or the push conflicted. Superseded by
    /// `ShpindexPositionOffer` (task 0101); kept so the stored schema is unchanged.
    var offerRev: Int64?

    init(bookId: String) {
        self.bookId = bookId
    }
}
