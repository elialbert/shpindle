// Purpose: A position offer for one Shpindex book (task 0101, booksync §16.6).
// When the server holds a position from another device that the client cannot
// simply adopt (a push `conflict`, or a pulled position while a local op is
// pending or an offer is open), the local position is kept and the server one is
// recorded here. The reader asks "Go there?" and answers it once.
//
// One row per `book_id`. A newer rev replaces an older one. The row is kept after
// it is answered so `answeredRev` stops the same rev being offered again.
//
// @coordinates-with: PersistenceActor+ShpindexPositionOffer.swift, SchemaV16.swift

import Foundation
import SwiftData

@Model
final class ShpindexPositionOffer {
    @Attribute(.unique) var bookId: String

    /// Server rev of the offered position.
    var rev: Int64 = 0
    /// Normalized Readium locator JSON of the offered position.
    var locatorData: Data?
    var totalProgression: Double?
    var deviceName: String?
    var clientTime: Date?
    /// `base_rev` of the local op that lost to the offer. Local saves made while the
    /// offer is open push on this base, so they never silently replace the offer.
    var localBaseRev: Int64 = 0
    /// Highest rev the user answered (Go or Stay); 0 when never answered.
    var answeredRev: Int64 = 0

    /// True while the offer waits for an answer.
    var isOpen: Bool { rev > answeredRev && locatorData != nil }

    init(bookId: String) {
        self.bookId = bookId
    }
}
