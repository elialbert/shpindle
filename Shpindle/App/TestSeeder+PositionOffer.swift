// Purpose: DEBUG-only seed for the position-offer prompt (task 0101). With
// `--seed-multi-chapter-epub --seed-position-offer`, links the fixture book to a
// fake Shpindex book and records an open offer from "iPad" at chapter 3, so the
// reader shows "Go there?" on open without a server.
//
// @coordinates-with: ShpindleApp.swift, TestSeeder.swift, ShpindexPositionOffer.swift

#if DEBUG

import Foundation
import SwiftData

extension TestSeeder {
    static let positionOfferArgument = "--seed-position-offer"

    static func seedPositionOffer(persistence: PersistenceActor) async {
        do {
            try await persistence.debugSeedPositionOffer()
        } catch {
            AppLogger.general.warning("failed to seed position offer: \(error)")
        }
    }
}

extension PersistenceActor {
    /// Links every local book to a fake Shpindex book and offers chapter 3 at 62%.
    func debugSeedPositionOffer() throws {
        let context = ModelContext(modelContainer)
        for (index, book) in try context.fetch(FetchDescriptor<Book>()).enumerated() {
            let bookId = "debug-offer-book-\(index)"
            context.insert(ShpindexSyncedBook(
                bookId: bookId, fingerprintKey: book.fingerprintKey,
                fileSha256: book.fingerprint.contentSHA256, rev: 1
            ))
            let offer = ShpindexPositionOffer(bookId: bookId)
            offer.rev = 5
            offer.locatorData = Data(
                #"{"href":"OEBPS/chapter3.xhtml","type":"application/xhtml+xml","locations":{"progression":0.3,"totalProgression":0.62}}"#.utf8
            )
            offer.totalProgression = 0.62
            offer.deviceName = "iPad"
            offer.clientTime = Date()
            context.insert(offer)
            // Task 0159: this device was reading chapter 2, so Back after Go has
            // a known destination.
            if ProcessInfo.processInfo.arguments.contains("--seed-local-position-bravo") {
                _ = try writeLocalPosition(
                    book: book,
                    locatorData: Data(#"{"href":"OEBPS/chapter2.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5,"totalProgression":0.37}}"#.utf8),
                    updatedAt: Date(), deviceId: "debug-local", in: context)
            }
        }
        try context.save()
    }
}

#endif
