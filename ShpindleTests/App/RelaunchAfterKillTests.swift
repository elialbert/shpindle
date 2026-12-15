// Purpose: Task 0205. iOS kills the app with no clean shutdown (jetsam, or a
// crash); the next launch opens the same on-disk store. Each test writes through
// the real persistence, drops every object without closing anything (the kill),
// opens a new container on the same file (the relaunch), and checks what is
// there: the place, notes and queued sync ops, nothing lost, nothing doubled.
//
// The restore flag's own kill points are in OpenBookRestoreTests.

import Foundation
import SwiftData
import Testing
import ReadiumShared
import ReadiumNavigator
@testable import Shpindle

@Suite("Relaunch after a kill (task 0205)", .serialized)
struct RelaunchAfterKillTests {
    private let storeURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("RelaunchAfterKillTests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("store.sqlite")

    private let fp = DocumentFingerprint(
        contentSHA256: String(repeating: "c", count: 64), fileByteCount: 4096, format: .epub)

    /// A "launch": a container over the test's store file.
    private func launch() throws -> PersistenceActor {
        PersistenceActor(modelContainer: try launchContainer())
    }

    private func launchContainer() throws -> ModelContainer {
        try FileManager.default.createDirectory(
            at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try ModelContainer(
            for: Schema(SchemaV17.models), configurations: [ModelConfiguration(url: storeURL)])
    }

    private func insertBook(_ persistence: PersistenceActor) async throws {
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fp.canonicalKey, title: "Killed Book", author: nil,
            coverImagePath: nil, fingerprint: fp,
            provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()))
    }

    private func locator(_ progression: Double, anchorAt offset: Int) throws -> ReadiumShared.Locator {
        let anchor = try #require(ContentAnchor(offset: offset, length: 9_000, prefix: "before ", suffix: "after"))
        return anchor.attached(to: ReadiumShared.Locator(
            href: RelativeURL(path: "ch3.xhtml")!, mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(progression: progression)))
    }

    @MainActor
    private func reader(_ persistence: PersistenceActor) -> ReadiumEPUBReaderViewModel {
        // A debounce that never fires on its own: only the background flush saves.
        ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/x.epub"), fingerprint: fp,
            persistence: persistence, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
    }

    @MainActor
    @Test func aTurnStillWaitingOnItsDebounceIsSavedByTheBackgroundFlushAndSurvivesTheKill() async throws {
        var persistence: PersistenceActor? = try launch()
        try await insertBook(persistence!)
        var open: ReadiumEPUBReaderViewModel? = reader(persistence!)
        open!.save(readiumLocator: try locator(0.47, anchorAt: 1900))
        // The app leaves the screen: the scene-phase handler flushes, then iOS kills it.
        await open!.onBackground()
        open = nil
        persistence = nil

        let relaunched = try launch()
        let saved = try await relaunched.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(saved?.legacyLocator?.progression == 0.47)
        _ = open
    }

    @MainActor
    @Test func aKillInTheForegroundKeepsTheLastFlushedPlaceWhole() async throws {
        var persistence: PersistenceActor? = try launch()
        try await insertBook(persistence!)
        var open: ReadiumEPUBReaderViewModel? = reader(persistence!)
        open!.save(readiumLocator: try locator(0.33, anchorAt: 1200))
        await open!.onBackground()
        // Back on screen, one more turn, and the process dies before its debounce.
        open!.save(readiumLocator: try locator(0.41, anchorAt: 2600))
        open = nil
        persistence = nil

        let relaunched = try launch()
        let saved = try await relaunched.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)
        #expect(saved?.legacyLocator?.progression == 0.33)
        #expect(saved?.readiumLocatorJSON != nil)
        _ = open
    }

    @Test func aHighlightWithANoteIsThereOnceAfterTheKill() async throws {
        var persistence: PersistenceActor? = try launch()
        try await insertBook(persistence!)
        let place = Shpindle.Locator(
            bookFingerprint: fp, href: "ch1.xhtml", progression: 0.2, totalProgression: 0.1,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: 10,
            charRangeEndUTF16: 30, textQuote: "the quoted words", textContextBefore: nil, textContextAfter: nil)
        _ = try await persistence!.addHighlight(
            locator: place, selectedText: "the quoted words", color: "yellow",
            note: "a note", toBookWithKey: fp.canonicalKey)
        persistence = nil

        let relaunched = try launch()
        let highlights = try await relaunched.fetchHighlights(forBookWithKey: fp.canonicalKey)
        #expect(highlights.count == 1)
        #expect(highlights.first?.note == "a note")
    }

    @Test func aSyncKilledMidPushResendsTheSameOpNotASecondOne() async throws {
        let container = try launchContainer()
        var persistence: PersistenceActor? = PersistenceActor(modelContainer: container)
        let context = ModelContext(container)
        let state = ShpindexPositionState(bookId: "book-1")
        let opId = UUID()
        state.pendingOpId = opId
        state.pendingLocatorData = Data(#"{"href":"c.xhtml","locations":{"progression":0.5}}"#.utf8)
        state.pendingClientTime = Date()
        context.insert(state)
        try context.save()

        // The push is claimed (marked sent) and the app dies before the reply.
        let claimed = try await persistence!.claimPositionOpsForPush()
        #expect(claimed.map(\.opId) == [opId])
        persistence = nil

        let relaunched = try launch()
        let retried = try await relaunched.claimPositionOpsForPush()
        // The same op id again: the server applies an op id once, so no duplicate.
        #expect(retried.map(\.opId) == [opId])
        #expect(try await relaunched.pendingPositionOpCount() == 1)
    }
}
