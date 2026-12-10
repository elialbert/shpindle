// Purpose: Position offers for Shpindex (task 0101, booksync §16.6). Records an
// offer when another device's position cannot be adopted, reads the open offer
// for a book, and applies the user's answer: Go moves the local position to the
// offer, Stay keeps it; both push with `base_rev` = offer rev. Also the shared
// local-position helpers (EPUB and PDF) that adoption and Go write through.
//
// @coordinates-with: ShpindexPositionOffer.swift, PersistenceActor+ShpindexPosition.swift,
//   ShpindexPositionSync.swift, ShpindexPositionOfferBanner.swift

import Foundation
import os
import PDFKit
import SwiftData

/// What the reader needs to ask about an open offer.
struct ShpindexPositionOfferInfo: Sendable, Equatable {
    let bookId: String
    let rev: Int64
    let deviceName: String?
    let totalProgression: Double?
    /// Where Go navigates: EPUB href and progression, or the PDF page.
    let locator: Locator
    /// The offered server locator. Answering checks it still matches (task 0105:
    /// after an epoch reset a new offer can reuse an old offer's rev).
    let locatorData: Data
}

enum ShpindexPositionOfferAnswer: String, Sendable {
    case go, stay
}

extension PersistenceActor {

    // MARK: - Reader API

    /// What a read of a book's offer found (task 0123: reading never writes).
    enum PositionOfferRead: Sendable, Equatable {
        case none
        case offer(ShpindexPositionOfferInfo)
        /// An open offer the local file cannot show (PDF page past the end). The
        /// caller closes it with `closeUnfittingPositionOffer`.
        case unfitting(bookId: String, rev: Int64)
    }

    /// The unanswered offer for a local book, or nil. Read-only.
    func openPositionOffer(bookFingerprintKey: String) async throws -> ShpindexPositionOfferInfo? {
        if case .offer(let info) = try readPositionOffer(bookFingerprintKey: bookFingerprintKey) { return info }
        return nil
    }

    /// Reads the open offer; an offer the local file cannot show is reported as
    /// `.unfitting`, not dropped here (task 0123: no save on the read path).
    func readPositionOffer(bookFingerprintKey: String) throws -> PositionOfferRead {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
        descriptor.fetchLimit = 1
        guard let book = try context.fetch(descriptor).first,
              let linked = try linkedSyncedBook(for: book, in: context),
              let offer = try positionOffer(bookId: linked.bookId, create: false, in: context),
              offer.isOpen, let data = offer.locatorData
        else { return .none }
        // Task 0105: an offer the local file cannot show is not shown: Go would
        // have nowhere to go.
        guard Self.offerFits(data, book: book),
              let locator = Self.localLocator(from: data, fingerprint: book.fingerprint) else {
            offerLogger.warning("Position offer rev \(offer.rev, privacy: .public): not valid for the local file")
            return .unfitting(bookId: offer.bookId, rev: offer.rev)
        }
        return .offer(ShpindexPositionOfferInfo(
            bookId: offer.bookId, rev: offer.rev, deviceName: offer.deviceName,
            totalProgression: offer.totalProgression ?? locator.totalProgression, locator: locator,
            locatorData: data
        ))
    }

    /// Closes offer `rev` of `bookId` when it is still the open one (task 0123).
    func closeUnfittingPositionOffer(bookId: String, rev: Int64) async throws {
        let context = ModelContext(modelContainer)
        guard let offer = try positionOffer(bookId: bookId, create: false, in: context),
              offer.isOpen, offer.rev == rev else { return }
        offer.answeredRev = offer.rev
        try context.save()
    }

    /// Answers the offer `rev` for `bookId`. Returns false when that offer is no
    /// longer open (already answered or replaced by a newer rev), when `shown` (the
    /// locator the user saw) no longer matches it, or when Go could not write the
    /// local position: the offer then stays open (task 0105).
    @discardableResult
    func answerPositionOffer(
        bookId: String, rev: Int64, answer: ShpindexPositionOfferAnswer, shown: Data? = nil
    ) async throws -> Bool {
        let context = ModelContext(modelContainer)
        guard let offer = try positionOffer(bookId: bookId, create: false, in: context),
              offer.isOpen, offer.rev == rev,
              shown.map({ ShpindexPositionLocator.samePlace($0, offer.locatorData) }) ?? true,
              let state = try positionState(bookId: bookId, create: true, in: context) else { return false }
        let book = try localBook(bookId: bookId, in: context)

        let locator: Data?
        switch answer {
        case .go:
            // No local book. When the server book is unlinked or purged it will never
            // have one: the answer closes the offer, with nothing to push (task 0123).
            // A linked book that is only missing for now keeps the offer, so it is
            // there to answer when the book comes back.
            guard let book else {
                guard try !isLinkedToServerBook(bookId: bookId, in: context) else { return false }
                locator = nil
                break
            }
            locator = offer.locatorData
            // Mark it answered only once the local position is written; a failed
            // write keeps the offer so it is asked again.
            var written = false
            if let data = offer.locatorData {
                do {
                    written = try writeLocalPosition(
                        book: book, locatorData: data, updatedAt: Date(),
                        deviceId: "shpindex-offer:" + (offer.deviceName ?? "server"), in: context
                    )
                } catch {
                    offerLogger.error("Position offer rev \(rev, privacy: .public): Go failed to write the local position (\(error.localizedDescription, privacy: .public)); offer kept")
                    throw error
                }
            }
            guard written else {
                offerLogger.error("Position offer rev \(rev, privacy: .public): Go could not write the local position; offer kept")
                return false
            }
        case .stay:
            if state.pendingOpId != nil, !state.pendingSent {
                locator = state.pendingLocatorData
            } else {
                locator = book.flatMap(Self.shpindexLocatorData(for:))
            }
        }

        offer.answeredRev = rev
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
        let book = try localBook(bookId: row.bookId, in: context)
        // Task 0105 (§16.6, locator validity): a position in a different file, or a
        // PDF page the local file does not have, is never offered.
        if let rowSha = row.fileSha256?.lowercased(), !rowSha.isEmpty,
           let localSha = try localFileSha256(bookId: row.bookId, book: book, in: context),
           rowSha != localSha {
            offerLogger.notice("Position offer rev \(row.rev, privacy: .public): file_sha256 differs from the local file; not offered")
            return false
        }
        if let book, !Self.offerFits(locatorData, book: book) {
            offerLogger.notice("Position offer rev \(row.rev, privacy: .public): not valid for the local file; not offered")
            return false
        }
        var local = localLocator
        if local == nil, let book {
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

    /// Closes the book's open offer, if any (task 0105): the server position it
    /// offered was deleted (tombstone, purge) or the book is gone.
    func closePositionOffer(bookId: String, in context: ModelContext) throws {
        guard let offer = try positionOffer(bookId: bookId, create: false, in: context), offer.isOpen else { return }
        offer.answeredRev = offer.rev
    }

    /// The hash of the file the offer would be shown in: the local book's, else the
    /// linked server book's. Lowercased; nil when unknown.
    private func localFileSha256(bookId: String, book: Book?, in context: ModelContext) throws -> String? {
        if let sha = book?.fingerprint.contentSHA256, !sha.isEmpty { return sha.lowercased() }
        let id = bookId
        let linked = try context.fetch(
            FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.bookId == id })
        ).first
        guard let sha = linked?.fileSha256, !sha.isEmpty else { return nil }
        return sha.lowercased()
    }

    /// Whether an offered locator points inside the local file. EPUB offers always
    /// fit (Readium resolves the href); a PDF page must be below the page count when
    /// the file can be read. An unreadable file is not a reason to drop the offer.
    static func offerFits(_ locatorData: Data, book: Book) -> Bool {
        guard book.fingerprint.format == .pdf else { return true }
        guard let page = ShpindexPositionLocator.pdfPage(of: locatorData) else { return false }
        guard let count = pdfPageCount(fingerprintKey: book.fingerprintKey) else { return true }
        return page < count
    }

    /// Page count of the imported PDF, or nil when it cannot be read. Cached per
    /// book (task 0123): a file's key is its content hash, so the count never
    /// changes and a refresh does not reopen the PDF.
    static func pdfPageCount(fingerprintKey: String) -> Int? {
        pdfPageCounts.count(for: fingerprintKey) {
            let url = ImportedBookFileURL.resolveExisting(fingerprintKey: fingerprintKey, format: "pdf")
            guard FileManager.default.fileExists(atPath: url.path),
                  let document = PDFDocument(url: url) else { return nil }
            return document.pageCount
        }
    }

    static let pdfPageCounts = PDFPageCountCache()

    private var offerLogger: Logger {
        Logger(subsystem: "com.elialbert.shpindle", category: "ShpindexPositionOffer")
    }

    // MARK: - Local position helpers (EPUB and PDF)

    /// Whether `bookId` is linked to a (not purged) library book of this device.
    func isLinkedToServerBook(bookId: String, in context: ModelContext) throws -> Bool {
        let id = bookId
        let linked = try context.fetch(FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.bookId == id })).first
        guard let linked, !linked.purged else { return false }
        return linked.fingerprintKey != nil
    }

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

/// Remembers PDF page counts by book key (task 0123), so reading an open offer
/// does not open the PDF each time. Only counts that were read are kept; an
/// unreadable file is tried again.
final class PDFPageCountCache: Sendable {
    private let counts = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    /// Forgets `key` (a file replaced under the same key; tests).
    func forget(_ key: String) {
        counts.withLock { _ = $0.removeValue(forKey: key) }
    }

    func count(for key: String, load: () -> Int?) -> Int? {
        if let cached = counts.withLock({ $0[key] }) { return cached }
        guard let loaded = load() else { return nil }
        counts.withLock { $0[key] = loaded }
        return loaded
    }
}
