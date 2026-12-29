// Purpose: Extension adding ReadingPositionPersisting conformance to PersistenceActor.
// Provides reading position save/load for the reader views.
//
// @coordinates-with: PersistenceActor.swift, ReadingPositionPersisting.swift,
//   ReadingPosition.swift

import Foundation
import os
import SwiftData

extension PersistenceActor: ReadingPositionPersisting {

    /// Loads the saved reading position for a book.
    func loadPosition(bookFingerprintKey: String) async throws -> Locator? {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey

        // Fetch via book -> readingPosition relationship
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            return nil
        }
        return book.readingPosition?.locator
    }

    /// Saves the current reading position for a book.
    /// Creates a new ReadingPosition if none exists, or updates the existing one.
    /// - Throws: `ImportError.bookNotFound` if the book doesn't exist.
    func savePosition(
        bookFingerprintKey: String,
        locator: Locator,
        deviceId: String
    ) async throws {
        guard locator.bookFingerprint.canonicalKey == bookFingerprintKey else {
            throw PersistenceError.recordNotFound("Locator fingerprint does not match book key")
        }
        // #109 WI-2 / #356: repair a non-finite (invalid) locator at the boundary
        // so the stored locator is always valid.
        let locator = locator.repairedForCanonicalization()

        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            throw ImportError.bookNotFound(bookFingerprintKey)
        }

        if let existing = book.readingPosition {
            existing.updateLocator(locator)
            // Gate-4 round-1 High (#42 WI-6): the legacy engine just wrote a
            // fresh position, so any previously-saved Readium `ShpindleLocator`
            // envelope is now stale. Clear it so a later flag-ON reopen does NOT
            // restore a stale Readium position that predates this legacy write
            // (`loadShpindleLocator` then returns nil → Readium opens at start).
            // The authoritative position for the legacy engine lives in `locator`.
            existing.vreaderLocatorData = nil
            existing.updatedAt = Date()
            existing.deviceId = deviceId
        } else {
            let position = ReadingPosition(
                locator: locator,
                updatedAt: Date(),
                deviceId: deviceId
            )
            position.book = book
            book.readingPosition = position
            context.insert(position)
        }

        // Task 0101: PDF pages sync like Readium positions (same save).
        let queued: Bool
        do {
            queued = try enqueueShpindexPDFPosition(book: book, legacy: locator, in: context)
        } catch {
            queued = false
            TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexPositionSync").error(
                "Position push: could not queue PDF page, local save kept: \(String(describing: error), privacy: .public)"
            )
        }
        try context.save()
        if queued {
            NotificationCenter.default.post(name: .shpindexPositionDidChange, object: nil)
        }
    }

    // MARK: - Engine-agnostic envelope (Feature #42 WI-6)

    /// Saves the engine-agnostic `ShpindleLocator` envelope AND the back-compat
    /// legacy `Locator` in one `context.save()` (dual-write). The Readium engine
    /// persists its position through this path so a reader of `loadPosition`
    /// (backup, sync, mode handoff) still finds an approximate position from
    /// the legacy leg. Mirrors `savePosition`'s fetch-book-or-throw + upsert
    /// shape; the envelope is JSON-encoded into `ReadingPosition.vreaderLocatorData`
    /// (the SchemaV8 additive column).
    /// - Throws: `ImportError.bookNotFound` if the book doesn't exist.
    func saveShpindleLocator(
        bookFingerprintKey: String,
        shpindleLocator: ShpindleLocator,
        legacyLocator: Locator,
        deviceId: String
    ) async throws {
        // Gate-4 round-1 Medium: mirror savePosition's fingerprint guard so a
        // caller cannot write book X's envelope/legacy locator into book Y's
        // ReadingPosition (which would corrupt both restore paths).
        guard shpindleLocator.fingerprintKey == bookFingerprintKey,
              legacyLocator.bookFingerprint.canonicalKey == bookFingerprintKey else {
            throw PersistenceError.recordNotFound(
                "Locator envelope/legacy fingerprint does not match book key"
            )
        }
        // #109 WI-2 / #356: repair a non-finite (invalid) legacy locator so the
        // stored fallback locator is always valid.
        let legacyLocator = legacyLocator.repairedForCanonicalization()

        let envelopeData = try JSONEncoder().encode(shpindleLocator)

        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            throw ImportError.bookNotFound(bookFingerprintKey)
        }

        if let existing = book.readingPosition {
            existing.updateLocator(legacyLocator)
            existing.vreaderLocatorData = envelopeData
            existing.updatedAt = Date()
            existing.deviceId = deviceId
        } else {
            let position = ReadingPosition(
                locator: legacyLocator,
                updatedAt: Date(),
                deviceId: deviceId
            )
            position.vreaderLocatorData = envelopeData
            position.book = book
            book.readingPosition = position
            context.insert(position)
        }

        // Task 92: queue a Shpindex position push for linked books (same save).
        // A sync-side failure must never cost the local position save.
        let queued: Bool
        do {
            queued = try enqueueShpindexPosition(
                book: book, envelope: shpindleLocator, legacy: legacyLocator, in: context
            )
        } catch {
            queued = false
            TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexPositionSync").error(
                "Position push: could not queue, local save kept: \(String(describing: error), privacy: .public)"
            )
        }
        try context.save()
        if queued {
            NotificationCenter.default.post(name: .shpindexPositionDidChange, object: nil)
        }
    }

    /// Loads the engine-agnostic `ShpindleLocator` envelope for a book. Returns
    /// nil when no position exists, the row predates the SchemaV8 column
    /// (`vreaderLocatorData == nil`), or the stored bytes fail to decode. The
    /// decode uses `try?` (never throws) — the SwiftData-safe posture documented
    /// on `ShpindleLocator`: a legacy / corrupt blob degrades to nil rather than
    /// crashing the reader open.
    func loadShpindleLocator(bookFingerprintKey: String) async throws -> ShpindleLocator? {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey

        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first,
              let data = book.readingPosition?.vreaderLocatorData else {
            return nil
        }
        return try? JSONDecoder().decode(ShpindleLocator.self, from: data)
    }

    /// Task 0159: the saved position and who wrote it, read together from one
    /// row, so a write landing in between cannot pair one position with
    /// another's provenance.
    struct SavedPositionSnapshot: Sendable, Equatable {
        var locator: Locator?
        var envelope: ShpindleLocator?
        /// Written by Shpindex sync (an adopted server position or an answered
        /// offer), not by this device's reader.
        var cameFromSync = false
    }

    func savedPositionSnapshot(bookFingerprintKey: String) throws -> SavedPositionSnapshot {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate<Book> { $0.fingerprintKey == key })
        descriptor.fetchLimit = 1
        guard let position = try context.fetch(descriptor).first?.readingPosition else {
            return SavedPositionSnapshot()
        }
        return SavedPositionSnapshot(
            locator: position.locator,
            envelope: position.vreaderLocatorData.flatMap { try? JSONDecoder().decode(ShpindleLocator.self, from: $0) },
            cameFromSync: Self.isSyncDeviceId(position.deviceId))
    }

    /// Sync writes positions as `shpindex:<device>` (adopted) or
    /// `shpindex-offer:<device>` (an offer's Go).
    nonisolated static func isSyncDeviceId(_ deviceId: String) -> Bool {
        deviceId.hasPrefix("shpindex:") || deviceId.hasPrefix("shpindex-offer:")
    }

    /// Updates the lastOpenedAt timestamp for a book.
    func updateLastOpened(bookFingerprintKey: String, date: Date) async throws {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            throw ImportError.bookNotFound(bookFingerprintKey)
        }

        book.lastOpenedAt = date
        try context.save()
    }
}

// MARK: - ShpindleLocatorPersisting (Feature #42 WI-6)

/// `PersistenceActor` is the sole real envelope store. The `saveShpindleLocator`
/// / `loadShpindleLocator` witnesses are defined in the extension above; this
/// declares the conformance so `ReadiumEPUBReaderViewModel` can take a narrow
/// `any ShpindleLocatorPersisting` (no silent-drop default — Gate-4 round-1 Med).
extension PersistenceActor: ShpindleLocatorPersisting {}
