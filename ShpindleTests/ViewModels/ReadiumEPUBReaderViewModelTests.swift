// Purpose: Feature #42 Phase 1 WI-6 — unit tests for the Readium EPUB reader's
// reading-position save/restore mapping + the PersistenceActor envelope-aware
// dual-write/read. Covers (1) the pure `ShpindleLocator` ↔ Readium `Locator`
// mapping pair (round-trip, engine tag, lossy legacy leg, edge cases, malformed
// JSON) and (2) the `saveShpindleLocator` / `loadShpindleLocator` round-trip
// through a REAL in-memory `PersistenceActor` (SchemaV8), including the legacy
// `locator` dual-write and the legacy-row (`vreaderLocatorData == nil`) read.
//
// The render itself (UIViewControllerRepresentable hosting
// EPUBNavigatorViewController + the locationDidChange→save wiring) is exercised
// by device verification, not here — these tests pin the testable seams.
//
// @coordinates-with Shpindle/ViewModels/ReadiumEPUBReaderViewModel.swift,
//   Shpindle/Models/ShpindleLocator.swift,
//   Shpindle/Services/PersistenceActor+ReadingPosition.swift

import Testing
import Foundation
import SwiftData
import ReadiumShared
import ReadiumNavigator
@testable import Shpindle

@Suite("ReadiumEPUBReaderViewModel position mapping (WI-6)")
struct ReadiumEPUBReaderViewModelTests {

    // MARK: - Fixtures

    private func fingerprint(format: BookFormat = .epub) -> DocumentFingerprint {
        DocumentFingerprint(
            contentSHA256: String(repeating: "e", count: 64),
            fileByteCount: 8192,
            format: format
        )
    }

    /// Builds a Readium `Locator` directly (no render needed) for the mapping
    /// tests. `String` is not `URLConvertible`; an EPUB spine href is a relative
    /// resource path, so `RelativeURL(path:)` is the faithful construction.
    private func readiumLocator(
        href: String,
        progression: Double?,
        mediaType: MediaType = .xhtml
    ) -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: RelativeURL(path: href)!,
            mediaType: mediaType,
            locations: ReadiumShared.Locator.Locations(progression: progression)
        )
    }

    // MARK: - makeShpindleLocator → readiumLocator round-trip

    @Test func makeShpindleLocator_roundTrips_preservesHrefAndProgression() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "chapter1.xhtml", progression: 0.42)

        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))

        #expect(restored.href.string == source.href.string)
        #expect(restored.locations.progression == 0.42)
    }

    @Test func makeShpindleLocator_setsReadiumEngineAndJSON() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "ch.xhtml", progression: 0.1)

        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )

        #expect(envelope.engine == .readium)
        #expect(envelope.readiumLocatorJSON != nil)
        #expect(envelope.fingerprintKey == fp.canonicalKey)
        #expect(envelope.originalFormat == .epub)
        #expect(envelope.schemaVersion == ShpindleLocator.currentSchemaVersion)
    }

    /// The legacy leg is a best-effort back-compat copy so the flag can flip OFF
    /// without total loss: href + progression are carried into the legacy Locator.
    @Test func makeShpindleLocator_carriesLossyLegacyLocator() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "part2/ch3.xhtml", progression: 0.75)

        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )
        let legacy = try #require(envelope.legacyLocator)

        // The legacy href is the canonical Readium string for the resource.
        #expect(legacy.href == source.href.string)
        #expect(legacy.progression == 0.75)
        #expect(legacy.bookFingerprint == fp)
    }

    // MARK: - readiumLocator(from:) guards on engine

    @Test func readiumLocator_returnsNil_forLegacyEngineEnvelope() {
        let fp = fingerprint()
        let legacy = Shpindle.Locator(
            bookFingerprint: fp, href: "ch1.xhtml", progression: 0.3,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        let envelope = ShpindleLocator(legacyLocator: legacy)
        #expect(envelope.engine == .epubWKWebView)
        #expect(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope) == nil)
    }

    @Test func readiumLocator_returnsNil_forMalformedReadiumJSON() {
        let fp = fingerprint()
        let envelope = ShpindleLocator(
            fingerprintKey: fp.canonicalKey, originalFormat: .epub,
            engine: .readium, readiumLocatorJSON: "{not valid json",
            legacyLocator: nil
        )
        // SwiftData-safe posture: a decode failure returns nil, never throws.
        #expect(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope) == nil)
    }

    @Test func readiumLocator_returnsNil_forNilReadiumJSON() {
        let fp = fingerprint()
        let envelope = ShpindleLocator(
            fingerprintKey: fp.canonicalKey, originalFormat: .epub,
            engine: .readium, readiumLocatorJSON: nil, legacyLocator: nil
        )
        #expect(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope) == nil)
    }

    // MARK: - Edge cases

    @Test func makeShpindleLocator_zeroProgression_roundTrips() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "start.xhtml", progression: 0.0)
        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))
        #expect(restored.locations.progression == 0.0)
        #expect(envelope.legacyLocator?.progression == 0.0)
    }

    /// Missing progression (nil) — Readium emits no `progression` key; the
    /// legacy leg carries nil and the round-trip preserves the absence.
    @Test func makeShpindleLocator_missingProgression_roundTrips() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "ch.xhtml", progression: nil)
        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))
        #expect(restored.href.string == source.href.string)
        #expect(restored.locations.progression == nil)
        #expect(envelope.legacyLocator?.progression == nil)
    }

    /// CJK href round-trips through UTF-8 JSON without mojibake.
    @Test func makeShpindleLocator_cjkHref_roundTrips() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "第一章.xhtml", progression: 0.5)
        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))
        #expect(restored.href.string == source.href.string)
        #expect(envelope.legacyLocator?.href == source.href.string)
        // The href must survive UTF-8 JSON round-trip without mojibake — the
        // canonical form decodes back to the original CJK characters.
        #expect(restored.href.string.removingPercentEncoding == "第一章.xhtml")
    }

    /// A percent-encoded / fragment-bearing href (RTL-ish + special chars) survives.
    @Test func makeShpindleLocator_specialCharHref_roundTrips() throws {
        let fp = fingerprint()
        let source = readiumLocator(href: "OEBPS/مرحبا%20بالعالم.xhtml", progression: 0.9)
        let envelope = try #require(
            ReadiumEPUBReaderViewModel.makeShpindleLocator(
                from: source, fingerprintKey: fp.canonicalKey,
                fingerprint: fp, originalFormat: .epub
            )
        )
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))
        #expect(restored.href.string == source.href.string)
    }
}

// MARK: - PersistenceActor envelope dual-write/read (WI-6)

@Suite("PersistenceActor ShpindleLocator dual-write (WI-6)")
struct PersistenceActorShpindleLocatorTests {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(SchemaV17.models)
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private func fingerprint() -> DocumentFingerprint {
        DocumentFingerprint(
            contentSHA256: String(repeating: "a", count: 64),
            fileByteCount: 4096, format: .epub
        )
    }

    private func insertBook(
        _ persistence: PersistenceActor, fp: DocumentFingerprint
    ) async throws {
        let record = BookRecord(
            fingerprintKey: fp.canonicalKey, title: "Readium Book", author: nil,
            coverImagePath: nil, fingerprint: fp,
            provenance: PersistenceTestHelper.makeProvenance(),
            addedAt: Date()
        )
        _ = try await persistence.insertBook(record)
    }

    private func makeEnvelope(_ fp: DocumentFingerprint) -> (ShpindleLocator, Shpindle.Locator) {
        let legacy = Shpindle.Locator(
            bookFingerprint: fp, href: "ch5.xhtml", progression: 0.55,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        let envelope = ShpindleLocator(
            fingerprintKey: fp.canonicalKey, originalFormat: .epub,
            engine: .readium,
            readiumLocatorJSON: #"{"href":"ch5.xhtml","type":"application/xhtml+xml","locations":{"progression":0.55}}"#,
            legacyLocator: legacy
        )
        return (envelope, legacy)
    }

    @Test func saveThenLoad_roundTripsEnvelope() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)
        let (envelope, legacy) = makeEnvelope(fp)

        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fp.canonicalKey,
            shpindleLocator: envelope, legacyLocator: legacy, deviceId: "dev-1"
        )

        let loaded = try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(loaded == envelope)
    }

    /// The dual-write: the legacy `locator` is ALSO written, so a flag-OFF
    /// reopen (legacy engine reads `loadPosition`) still finds a position.
    @Test func save_alsoWritesLegacyLocator() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)
        let (envelope, legacy) = makeEnvelope(fp)

        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fp.canonicalKey,
            shpindleLocator: envelope, legacyLocator: legacy, deviceId: "dev-1"
        )

        let legacyLoaded = try await persistence.loadPosition(bookFingerprintKey: fp.canonicalKey)
        #expect(legacyLoaded?.href == "ch5.xhtml")
        #expect(legacyLoaded?.progression == 0.55)
    }

    /// A pre-existing row that predates the column (vreaderLocatorData == nil)
    /// loads back as nil cleanly — no decode crash.
    @Test func loadShpindleLocator_legacyRowWithoutEnvelope_returnsNil() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)

        // Write only the legacy locator via the existing savePosition path.
        let legacy = Shpindle.Locator(
            bookFingerprint: fp, href: "ch1.xhtml", progression: 0.2,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        try await persistence.savePosition(
            bookFingerprintKey: fp.canonicalKey, locator: legacy, deviceId: "dev-1"
        )

        let loaded = try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(loaded == nil)
    }

    /// No row at all → nil (not a throw).
    @Test func loadShpindleLocator_noPosition_returnsNil() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)

        let loaded = try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(loaded == nil)
    }

    /// Saving twice overwrites the existing row's envelope (no duplicate rows).
    @Test func saveShpindleLocator_isIdempotentOnReSave() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)
        let (envelope1, legacy1) = makeEnvelope(fp)

        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fp.canonicalKey,
            shpindleLocator: envelope1, legacyLocator: legacy1, deviceId: "dev-1"
        )

        let legacy2 = Shpindle.Locator(
            bookFingerprint: fp, href: "ch9.xhtml", progression: 0.95,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        let envelope2 = ShpindleLocator(
            fingerprintKey: fp.canonicalKey, originalFormat: .epub,
            engine: .readium,
            readiumLocatorJSON: #"{"href":"ch9.xhtml","type":"application/xhtml+xml","locations":{"progression":0.95}}"#,
            legacyLocator: legacy2
        )
        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fp.canonicalKey,
            shpindleLocator: envelope2, legacyLocator: legacy2, deviceId: "dev-1"
        )

        let loaded = try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(loaded == envelope2)
        let legacyLoaded = try await persistence.loadPosition(bookFingerprintKey: fp.canonicalKey)
        #expect(legacyLoaded?.href == "ch9.xhtml")
    }

    /// Gate-4 round-1 High: after a Readium envelope is saved, a legacy
    /// `savePosition` (flag flipped OFF, legacy engine writes a newer position)
    /// must CLEAR the stale envelope — otherwise a later flag-ON reopen would
    /// restore the stale Readium position that predates the legacy write.
    @Test func legacySavePosition_clearsStaleReadiumEnvelope() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)
        let (envelope, legacy) = makeEnvelope(fp)

        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fp.canonicalKey,
            shpindleLocator: envelope, legacyLocator: legacy, deviceId: "dev-1"
        )
        #expect(try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey) != nil)

        // Legacy engine writes a newer position.
        let newer = Shpindle.Locator(
            bookFingerprint: fp, href: "ch7.xhtml", progression: 0.7,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        try await persistence.savePosition(
            bookFingerprintKey: fp.canonicalKey, locator: newer, deviceId: "dev-1"
        )

        // Envelope cleared → flag-ON restore won't resurrect the stale position.
        #expect(try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey) == nil)
        // The legacy position is the newer one.
        let legacyLoaded = try await persistence.loadPosition(bookFingerprintKey: fp.canonicalKey)
        #expect(legacyLoaded?.href == "ch7.xhtml")
    }

    /// Gate-4 round-1 Medium: a fingerprint mismatch (book X's envelope written
    /// to book Y) is rejected, mirroring `savePosition`'s guard.
    @Test func saveShpindleLocator_mismatchedFingerprint_throws() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)
        let (envelope, legacy) = makeEnvelope(fp)

        await #expect(throws: (any Error).self) {
            try await persistence.saveShpindleLocator(
                bookFingerprintKey: "epub:\(String(repeating: "f", count: 64)):99",
                shpindleLocator: envelope, legacyLocator: legacy, deviceId: "dev-1"
            )
        }
    }

    /// Gate-4 round-1 High (fix 1): `closeAndFlush()` persists a still-pending
    /// debounced save WITHOUT waiting out the debounce — a dismiss before the
    /// timer fires must not lose the final position. Drives the VM's real
    /// save→pending→flush path through a real PersistenceActor.
    @MainActor
    @Test func closeAndFlush_persistsPendingDebouncedSave() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)

        let vm = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"),
            fingerprint: fp,
            persistence: persistence,
            deviceId: "dev-1",
            positionSaveDebounceNs: 60_000_000_000  // 60s — far longer than the test
        )
        let loc = ReadiumShared.Locator(
            href: RelativeURL(path: "ch3.xhtml")!,
            mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(progression: 0.33)
        )
        vm.save(readiumLocator: loc)  // schedules the (60s) debounce; pending set
        await vm.closeAndFlush()      // must flush the pending save immediately

        let loaded = try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(loaded?.engine == .readium)
        #expect(loaded?.legacyLocator?.progression == 0.33)
    }

    /// Review 184 P2 (task 0173): a reported location with the same chapter
    /// and content anchor as the last one saved is a relayout (fonts, a line
    /// fit, rotation), not the reader moving: it is not saved again, so it
    /// reaches neither the store nor sync. A new anchor is saved.
    @MainActor
    @Test func relayoutOfTheSavedAnchorIsNotSavedAgain() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        let fp = fingerprint()
        try await insertBook(persistence, fp: fp)
        func vm() -> ReadiumEPUBReaderViewModel {
            ReadiumEPUBReaderViewModel(
                fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fp,
                persistence: persistence, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        }
        func locator(_ progression: Double, anchorAt offset: Int) throws -> ReadiumShared.Locator {
            let anchor = try #require(ContentAnchor(offset: offset, length: 9_000, prefix: "before ", suffix: "after"))
            return anchor.attached(to: ReadiumShared.Locator(
                href: RelativeURL(path: "ch3.xhtml")!, mediaType: .xhtml,
                locations: ReadiumShared.Locator.Locations(progression: progression)))
        }

        let reader = vm()
        reader.save(readiumLocator: try locator(0.33, anchorAt: 1200))
        // Bigger type: the same text, a later page of more pages.
        reader.save(readiumLocator: try locator(0.41, anchorAt: 1200))
        await reader.closeAndFlush()
        #expect(try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)?
            .legacyLocator?.progression == 0.33)

        // Reopened in another layout: the restored place is the saved one.
        let reopened = vm()
        _ = await reopened.restoredReadiumLocator()
        reopened.save(readiumLocator: try locator(0.45, anchorAt: 1200))
        await reopened.closeAndFlush()
        #expect(try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)?
            .legacyLocator?.progression == 0.33)

        // The reader turns: a new anchor is saved.
        let turned = vm()
        _ = await turned.restoredReadiumLocator()
        turned.save(readiumLocator: try locator(0.47, anchorAt: 1900))
        await turned.closeAndFlush()
        #expect(try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)?
            .legacyLocator?.progression == 0.47)
    }

    /// PR #184 round 2: a failed write is not "saved": the place stays
    /// pending for the next flush, and a later report of the same place (a
    /// relayout) is saved again rather than skipped.
    @MainActor
    @Test func failedWriteOfAPlaceIsRetried() async throws {
        let fp = fingerprint()
        func locator(_ progression: Double) throws -> ReadiumShared.Locator {
            let anchor = try #require(ContentAnchor(offset: 1200, length: 9_000, prefix: "before ", suffix: "after"))
            return anchor.attached(to: ReadiumShared.Locator(
                href: RelativeURL(path: "ch3.xhtml")!, mediaType: .xhtml,
                locations: ReadiumShared.Locator.Locations(progression: progression)))
        }
        func vm(_ store: FlakyLocatorStore) -> ReadiumEPUBReaderViewModel {
            ReadiumEPUBReaderViewModel(
                fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fp,
                persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        }

        // A later report of the same place saves again.
        let store = FlakyLocatorStore(failures: 1)
        let reader = vm(store)
        reader.save(readiumLocator: try locator(0.33))
        await reader.onBackground()
        reader.save(readiumLocator: try locator(0.41))
        await reader.closeAndFlush()
        #expect(await store.savedProgressions == [0.41])

        // With no later report, the next flush writes the kept one.
        let other = FlakyLocatorStore(failures: 1)
        let second = vm(other)
        second.save(readiumLocator: try locator(0.33))
        await second.onBackground()
        await second.closeAndFlush()
        #expect(await other.savedProgressions == [0.33])
    }

    /// Task 0181: the reader leaves a saved place, the write of the new one
    /// fails, and they come back. The failed place is no longer where they
    /// are: it must not be written on close.
    @MainActor
    @Test func failedWriteOfAPlaceLeftAgainIsNotWrittenLater() async throws {
        let store = FlakyLocatorStore(failingWrites: [2])
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground()
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        await reader.onBackground() // fails
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.closeAndFlush()
        #expect(await store.savedProgressions.last == 0.33)
    }

    /// Task 0181: a newer place is reported while the write of an older one is
    /// in flight, and that write fails. The newer place is the one pending,
    /// so a later return to the saved place is a move and must be saved.
    @MainActor
    @Test func failedWriteDoesNotForgetANewerPlace() async throws {
        let store = FlakyLocatorStore(failingWrites: [2], holdingWrite: 2)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground()
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flush = Task { @MainActor in await reader.onBackground() }
        await store.waitUntilHeld()
        reader.save(readiumLocator: try anchoredLocator(0.47, anchorAt: 2600))
        await store.release()
        await flush.value
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.closeAndFlush()
        #expect(await store.savedProgressions.last == 0.33)
    }

    /// Task 0203: a failed write of an older place must not put it back as
    /// pending when a newer place was queued (and written) while it was in
    /// flight: close would write the stale place over the newer one.
    @MainActor
    @Test func failedWriteDoesNotRestoreAPlaceOverANewerQueuedWrite() async throws {
        let store = FlakyLocatorStore(failingWrites: [2], holdingWrite: 2)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground() // P is written
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flushA = Task { @MainActor in await reader.onBackground() } // A: held, fails
        await store.waitUntilHeld()
        reader.save(readiumLocator: try anchoredLocator(0.47, anchorAt: 2600))
        let flushB = Task { @MainActor in await reader.onBackground() } // B queued behind A
        // Barrier: B has consumed pending and is queued before A is released.
        while reader.hasPendingPlace { await Task.yield() }
        await store.release()
        await flushA.value
        await flushB.value
        await reader.closeAndFlush()
        #expect(await store.savedProgressions == [0.33, 0.47])
    }

    /// Task 0203 (PR review): the older failure must not roll back the
    /// "last saved" place either when the same place was queued again.
    @MainActor
    @Test func failedWriteDoesNotForgetANewerWriteOfTheSamePlace() async throws {
        let store = FlakyLocatorStore(failingWrites: [2], holdingWrite: 2)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground() // P
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flushA = Task { @MainActor in await reader.onBackground() } // A: held, fails
        await store.waitUntilHeld()
        reader.save(readiumLocator: try anchoredLocator(0.47, anchorAt: 2600))
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flushA2 = Task { @MainActor in await reader.onBackground() } // A again, queued
        while reader.hasPendingPlace { await Task.yield() }
        await store.release()
        await flushA.value
        await flushA2.value
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.closeAndFlush()
        #expect(await store.savedProgressions.last == 0.33)
    }

    /// Task 0203 (PR review): close waits for a background write still in flight.
    @MainActor
    @Test func closeWaitsForAWriteInFlightFromABackgroundFlush() async throws {
        let store = FlakyLocatorStore(failingWrites: [], holdingWrite: 2)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground()
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flush = Task { @MainActor in await reader.onBackground() }
        await store.waitUntilHeld()
        var closed = false
        let close = Task { @MainActor in
            await reader.closeAndFlush()
            closed = true
        }
        // Barrier: close has entered teardown (and is waiting on the write).
        while !reader.isClosedForTests { await Task.yield() }
        #expect(!closed)
        await store.release()
        await close.value
        #expect(await store.savedProgressions == [0.33, 0.41])
        await flush.value
    }

    /// Task 0203 (PR review round 2): the write in flight fails while close
    /// waits for it; close writes that place once more.
    @MainActor
    @Test func writeFailingDuringCloseIsRetriedOnce() async throws {
        let store = FlakyLocatorStore(failingWrites: [2], holdingWrite: 2)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground()
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flush = Task { @MainActor in await reader.onBackground() } // A: held, fails
        await store.waitUntilHeld()
        let close = Task { @MainActor in await reader.closeAndFlush() }
        while !reader.isClosedForTests { await Task.yield() }
        await store.release()
        await flush.value
        await close.value
        #expect(await store.savedProgressions == [0.33, 0.41])
    }

    /// A store that keeps failing: close still returns, and writes once more only.
    @MainActor
    @Test func closeReturnsWhenTheStoreKeepsFailing() async throws {
        let store = FlakyLocatorStore(failingWrites: [2, 3, 4, 5], holdingWrite: 2)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground()
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        let flush = Task { @MainActor in await reader.onBackground() }
        await store.waitUntilHeld()
        let close = Task { @MainActor in await reader.closeAndFlush() }
        while !reader.isClosedForTests { await Task.yield() }
        await store.release()
        await flush.value
        await close.value
        #expect(await store.writeCount == 3) // P, failed A, one retry
        #expect(await store.savedProgressions == [0.33])
    }

    /// Task 0181 (PR #202 review): the retry of a failed place is already
    /// being written when the reader comes back to the saved place. That
    /// return must still be saved, after the retry.
    @MainActor
    @Test func returnDuringTheRetryOfAFailedPlaceIsSaved() async throws {
        let store = FlakyLocatorStore(failingWrites: [2], holdingWrite: 3)
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await reader.onBackground()
        reader.save(readiumLocator: try anchoredLocator(0.41, anchorAt: 1900))
        await reader.onBackground() // fails; the place stays pending
        let retry = Task { @MainActor in await reader.onBackground() }
        await store.waitUntilHeld() // the retry is being written
        reader.save(readiumLocator: try anchoredLocator(0.33, anchorAt: 1200))
        await store.release()
        await retry.value
        await reader.closeAndFlush()
        #expect(await store.savedProgressions.last == 0.33)
    }

    /// Task 0181: the host notes the place it restores, so the restore's own
    /// report of it (same chapter and anchor, any layout) writes nothing.
    @MainActor
    @Test func restoredPlaceIsNotWrittenAgain() async throws {
        let store = FlakyLocatorStore(failingWrites: [])
        let reader = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fingerprint(),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        reader.noteRestoredPlace(try anchoredLocator(0.33, anchorAt: 1200))
        reader.save(readiumLocator: try anchoredLocator(0.36, anchorAt: 1200))
        await reader.closeAndFlush()
        #expect(await store.savedProgressions.isEmpty)
    }

    private func anchoredLocator(_ progression: Double, anchorAt offset: Int) throws -> ReadiumShared.Locator {
        let anchor = try #require(ContentAnchor(offset: offset, length: 9_000, prefix: "before ", suffix: "after"))
        return anchor.attached(to: ReadiumShared.Locator(
            href: RelativeURL(path: "ch3.xhtml")!, mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(progression: progression)))
    }
}

/// Fails the writes numbered in `failingWrites` (1-based), records the
/// others, and can hold one write until `release()`.
private actor FlakyLocatorStore: ShpindleLocatorPersisting {
    private let failingWrites: Set<Int>
    private let holdingWrite: Int?
    private var writes = 0
    var writeCount: Int { writes }
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var savedProgressions: [Double?] = []

    /// Fails the first `failures` writes.
    init(failures: Int) { self.init(failingWrites: Set((0 ..< failures).map { $0 + 1 })) }

    init(failingWrites: Set<Int>, holdingWrite: Int? = nil) {
        self.failingWrites = failingWrites
        self.holdingWrite = holdingWrite
    }

    func saveShpindleLocator(
        bookFingerprintKey: String, shpindleLocator: ShpindleLocator, legacyLocator: Shpindle.Locator, deviceId: String
    ) async throws {
        writes += 1
        let write = writes
        if write == holdingWrite {
            await withCheckedContinuation { continuation in
                held = continuation
                heldWaiters.forEach { $0.resume() }
                heldWaiters = []
            }
        }
        if failingWrites.contains(write) {
            throw CocoaError(.fileWriteUnknown)
        }
        savedProgressions.append(legacyLocator.progression)
    }

    /// Returns once the held write is waiting.
    func waitUntilHeld() async {
        if held != nil { return }
        await withCheckedContinuation { heldWaiters.append($0) }
    }

    func release() {
        held?.resume()
        held = nil
    }

    func loadShpindleLocator(bookFingerprintKey: String) async throws -> ShpindleLocator? { nil }
}
