// Purpose: Position offers for Shpindex (task 0101, booksync §16.6). Records an
// offer when another device's position cannot be adopted, reads the open offer
// for a book, and applies the user's answer: Go moves the local position to the
// offer, Stay keeps it; both push with `base_rev` = offer rev. Also the shared
// local-position helpers (EPUB and PDF) that adoption and Go write through.
//
// @coordinates-with: ShpindexPositionOffer.swift, PersistenceActor+ShpindexPosition.swift,
//   ShpindexPositionSync.swift, ShpindexPositionOfferBanner.swift

import Foundation
import SwiftData

/// What the reader needs to ask about an open offer.
struct ShpindexPositionOfferInfo: Sendable, Equatable {
    let bookId: String
    let rev: Int64
    let deviceName: String?
    let totalProgression: Double?
    /// Where Go navigates: EPUB href and progression, or the PDF page.
    let locator: Locator
}

enum ShpindexPositionOfferAnswer: String, Sendable {
    case go, stay
}

extension PersistenceActor {

    // MARK: - Reader API

    /// The unanswered offer for a local book, or nil.
    func openPositionOffer(bookFingerprintKey: String) async throws -> ShpindexPositionOfferInfo? {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
        descriptor.fetchLimit = 1
        guard let book = try context.fetch(descriptor).first,
              let linked = try linkedSyncedBook(for: book, in: context),
              let offer = try positionOffer(bookId: linked.bookId, create: false, in: context),
              offer.isOpen,
              let locator = Self.localLocator(from: offer.locatorData, fingerprint: book.fingerprint)
        else { return nil }
        return ShpindexPositionOfferInfo(
            bookId: offer.bookId, rev: offer.rev, deviceName: offer.deviceName,
            totalProgression: offer.totalProgression ?? locator.totalProgression, locator: locator
        )
    }

    /// Answers the offer `rev` for `bookId`. Returns false when that offer is no
    /// longer open (already answered or replaced by a newer rev).
    @discardableResult
    func answerPositionOffer(
        bookId: String, rev: Int64, answer: ShpindexPositionOfferAnswer
    ) async throws -> Bool {
        let context = ModelContext(modelContainer)
        guard let offer = try positionOffer(bookId: bookId, create: false, in: context),
              offer.isOpen, offer.rev == rev,
              let state = try positionState(bookId: bookId, create: true, in: context) else { return false }
        offer.answeredRev = rev
        let book = try localBook(bookId: bookId, in: context)

        let locator: Data?
        switch answer {
        case .go:
            locator = offer.locatorData
            if let book, let data = offer.locatorData {
                _ = try writeLocalPosition(
                    book: book, locatorData: data, updatedAt: Date(),
                    deviceId: "shpindex-offer:" + (offer.deviceName ?? "server"), in: context
                )
            }
        case .stay:
            if state.pendingOpId != nil, !state.pendingSent {
                locator = state.pendingLocatorData
            } else {
                locator = book.flatMap(Self.shpindexLocatorData(for:))
            }
        }

        var queued = false
        if let locator {
            // §16.2: a sent op is never modified; answering mints a new op if needed.
            if state.pendingOpId == nil || state.pendingSent {
                state.pendingOpId = UUID()
                state.pendingSent = false
            }
            state.pendingLocatorData = locator
            let id = bookId
            let linked = try context.fetch(
                FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.bookId == id })
            ).first
            state.pendingFileSha256 = linked?.fileSha256 ?? book?.fingerprint.contentSHA256
            state.pendingClientTime = Date()
            state.pendingBaseRev = rev
            queued = true
        }
        try context.save()
        if queued {
            NotificationCenter.default.post(name: .shpindexPositionDidChange, object: nil)
        }
        return true
    }

    // MARK: - Recording (inside push / pull contexts)

    func positionOffer(
        bookId: String, create: Bool, in context: ModelContext
    ) throws -> ShpindexPositionOffer? {
        let id = bookId
        var descriptor = FetchDescriptor<ShpindexPositionOffer>(predicate: #Predicate { $0.bookId == id })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first { return existing }
        guard create else { return nil }
        let offer = ShpindexPositionOffer(bookId: bookId)
        context.insert(offer)
        return offer
    }

    /// Records `row` as the book's offer (§16.6) unless that rev was answered, an
    /// open offer is newer, or the local position is already at the same place.
    /// `localBaseRev` is the base of the local op that lost; `localLocator` the
    /// local position when an op holds it. Returns true when an offer was recorded.
    @discardableResult
    func recordPositionOffer(
        _ row: ShpindexPulledPosition, state: ShpindexPositionState,
        localBaseRev: Int64?, localLocator: Data?, in context: ModelContext
    ) throws -> Bool {
        guard !row.deleted, let locatorData = row.locatorData else { return false }
        let existing = try positionOffer(bookId: row.bookId, create: false, in: context)
        if let existing {
            if row.rev <= existing.answeredRev { return false }
            if existing.isOpen, row.rev < existing.rev { return false }
        }
        var local = localLocator
        if local == nil, let book = try localBook(bookId: row.bookId, in: context) {
            local = Self.shpindexLocatorData(for: book)
        }
        if ShpindexPositionLocator.samePlace(local, locatorData) {
            // Both devices are at the same place: nothing to ask. An unsent op can
            // go on the new base; any older open offer is moot.
            if state.pendingOpId != nil, !state.pendingSent {
                state.pendingBaseRev = max(state.pendingBaseRev, row.rev)
            }
            if let existing, existing.isOpen { existing.answeredRev = existing.rev }
            return false
        }
        let base = localBaseRev ?? (existing?.isOpen == true ? existing?.localBaseRev : nil) ?? 0
        guard let offer = try positionOffer(bookId: row.bookId, create: true, in: context) else { return false }
        offer.rev = row.rev
        offer.locatorData = locatorData
        offer.totalProgression = row.totalProgression
            ?? ShpindexPositionLocator.summary(of: locatorData)?.totalProgression
        offer.deviceName = row.deviceName
        offer.clientTime = row.clientTime ?? row.updatedAt
        offer.localBaseRev = base
        return true
    }

    // MARK: - Local position helpers (EPUB and PDF)

    /// The local book linked to a server `book_id`, or nil.
    func localBook(bookId: String, in context: ModelContext) throws -> Book? {
        let id = bookId
        let linkedDescriptor = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.bookId == id })
        guard let linked = try context.fetch(linkedDescriptor).first, !linked.purged,
              let key = linked.fingerprintKey else { return nil }
        var bookDescriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
        bookDescriptor.fetchLimit = 1
        return try context.fetch(bookDescriptor).first
    }

    /// The book's current local position as a server locator, or nil.
    static func shpindexLocatorData(for book: Book) -> Data? {
        guard let position = book.readingPosition else { return nil }
        if book.fingerprint.format == .pdf {
            let legacy = position.locator
            guard let page = legacy.page else { return nil }
            return ShpindexPositionLocator.pdfLocator(page: page, totalProgression: legacy.totalProgression)
        }
        guard let data = position.vreaderLocatorData,
              let envelope = try? JSONDecoder().decode(VReaderLocator.self, from: data),
              envelope.engine == .readium, let json = envelope.readiumLocatorJSON else { return nil }
        return ShpindexPositionLocator.normalize(
            Data(json.utf8), fallbackTotalProgression: position.locator.totalProgression
        )
    }

    /// A reader `Locator` for a server locator in a book of `fingerprint`'s format.
    static func localLocator(from data: Data?, fingerprint: DocumentFingerprint) -> Locator? {
        guard let data, let summary = ShpindexPositionLocator.summary(of: data) else { return nil }
        switch fingerprint.format {
        case .pdf:
            guard let page = ShpindexPositionLocator.pdfPage(of: data) else { return nil }
            return Locator(
                bookFingerprint: fingerprint, href: nil, progression: nil,
                totalProgression: summary.totalProgression, cfi: nil, page: page,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            ).repairedForCanonicalization()
        case .epub, .azw3:
            return Locator(
                bookFingerprint: fingerprint, href: summary.href, progression: summary.progression,
                totalProgression: summary.totalProgression, cfi: nil, page: nil,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            ).repairedForCanonicalization()
        default:
            return nil
        }
    }

    /// Writes a server locator into the book's `ReadingPosition`. EPUB keeps a
    /// Readium envelope; PDF stores the page in the legacy locator, as its reader does.
    func writeLocalPosition(
        book: Book, locatorData: Data, updatedAt: Date, deviceId: String, in context: ModelContext
    ) throws -> Bool {
        let fingerprint = book.fingerprint
        guard let legacy = Self.localLocator(from: locatorData, fingerprint: fingerprint) else { return false }
        var envelopeData: Data?
        if fingerprint.format != .pdf {
            guard let json = String(data: locatorData, encoding: .utf8) else { return false }
            let envelope = VReaderLocator(
                fingerprintKey: book.fingerprintKey, originalFormat: fingerprint.format,
                engine: .readium, readiumLocatorJSON: json, legacyLocator: legacy
            )
            envelopeData = try JSONEncoder().encode(envelope)
        }
        if let existing = book.readingPosition {
            existing.updateLocator(legacy)
            existing.vreaderLocatorData = envelopeData
            existing.updatedAt = updatedAt
            existing.deviceId = deviceId
        } else {
            let position = ReadingPosition(locator: legacy, updatedAt: updatedAt, deviceId: deviceId)
            position.vreaderLocatorData = envelopeData
            position.book = book
            book.readingPosition = position
            context.insert(position)
        }
        return true
    }
}
