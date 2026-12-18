import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Task 0107: device-library intents (sync-protocol.md §21) against a stubbed server.
@MainActor
@Suite(.serialized)
struct ShpindexDeviceLibraryTests {

    // MARK: - Paging and since_rev

    @Test func pagesTheSnapshotAndRefreshesWithSinceRev() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(201), b = Shelf(202)
        fixture.server.shelves = [a, b]
        fixture.server.pageSize = 1
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 7), b.bookID: .init(state: "pinned", rev: 8)]
        fixture.server.head = 8

        await fixture.library.reconcile()

        let reads = fixture.server.requests.filter { $0.url.path.hasSuffix("/library/desired") }.map(\.query)
        // Full snapshot: two pages, the second continues the first.
        #expect(reads[0]["since_rev"] == nil)
        #expect(reads[0]["page_token"] == nil)
        #expect(reads[0]["limit"] == "500")
        #expect(reads[1]["page_token"] == "page:1")
        #expect(reads[1]["since_rev"] == nil)
        // Refreshes before and after the download batch use the snapshot's head.
        #expect(reads.dropFirst(2).allSatisfy { $0["since_rev"] == "8" })
        #expect(reads.count >= 3)
        let state = fixture.savedState()
        #expect(state.headRev == 8)
        #expect(state.intents[a.bookID]?.state == .pinned)
        #expect(state.intents[b.bookID]?.state == .pinned)
        #expect(try fixture.report(for: a)?["outcome"] as? String == "downloaded")
        #expect(try fixture.report(for: b)?["outcome"] as? String == "downloaded")
    }

    @Test func sinceRevDeltaMergesWithoutClearingAndPersistsHead() {
        var state = ShpindexDeviceLibraryState()
        let context = ShpindexLibraryContext(epoch: "ep1", tenantID: LibraryServer.tenant)
        state.adoptSnapshot(context: context, headRev: 10, intents: [
            "a": .init(state: .pinned, rev: 9, removed: false),
            "b": .init(state: .evicted, rev: 10, removed: false)
        ])
        state.mergeDelta(headRev: 12, intents: ["a": .init(state: nil, rev: 12, removed: false)])
        #expect(state.headRev == 12)
        #expect(state.intents["a"]?.state == nil)
        #expect(state.intents["a"]?.rev == 12)
        // Missing delta rows never clear an intent.
        #expect(state.intents["b"]?.state == .evicted)
        // An older row in a delta never replaces a newer one.
        state.mergeDelta(headRev: 12, intents: ["b": .init(state: .pinned, rev: 3, removed: false)])
        #expect(state.intents["b"]?.state == .evicted)
    }

    @Test func libraryChangedWhilePagingRestartsTheSnapshot() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(203)
        try await fixture.holdLinked(a)
        fixture.server.pageSize = 1
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 3), Shelf(204).bookID: .init(state: nil, rev: 4)]
        fixture.server.head = 4
        var conflicts = 1
        fixture.server.beforeDesired = { request in
            guard request.query["page_token"] != nil, conflicts > 0 else { return nil }
            conflicts -= 1
            return .init(statusCode: 409, body: Data(#"{"code":"precondition_failed","reason":"library_changed"}"#.utf8))
        }
        await fixture.library.reconcile()
        let firstPages = fixture.server.requests.filter {
            $0.url.path.hasSuffix("/library/desired") && $0.query["page_token"] == nil && $0.query["since_rev"] == nil
        }
        #expect(firstPages.count == 2)
        #expect(fixture.savedState().intents.count == 2)
        #expect(try fixture.report(for: a)?["outcome"] as? String == "observed")
    }

    // MARK: - Reset and epoch

    @Test func epochChangeDropsOldReportsAndBackoff() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(205)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 5)]
        fixture.server.head = 5
        fixture.server.fileFailure = URLError(.notConnectedToInternet)
        // Registration succeeds; the failure report is not acknowledged.
        fixture.server.reportResponder = { items in items.isEmpty ? nil : .init(statusCode: 503) }
        await fixture.library.reconcile()
        var state = fixture.savedState()
        let oldOps = Set(state.outbox.map { $0.item.opID.uuidString.lowercased() })
        #expect(oldOps.count == 1)
        #expect(state.failures[a.bookID] != nil)

        // The server restored a backup: new epoch, same tenant. §9 recovery has run.
        try await fixture.setSyncContext(epoch: "ep2")
        fixture.server.epoch = "ep2"
        fixture.server.reportResponder = nil
        fixture.server.fileFailure = nil
        fixture.server.reports = []
        fixture.server.staleEpochs = ["ep1"]
        await fixture.library.reconcile()

        state = fixture.savedState()
        #expect(state.context?.epoch == "ep2")
        #expect(state.outbox.isEmpty)
        // The old op was offered once with its own epoch, then dropped; never replayed under the new one.
        let replays = fixture.server.reports.filter { $0["epoch"] as? String == "ep2" }
            .flatMap { ($0["items"] as? [[String: Any]]) ?? [] }
            .filter { oldOps.contains($0["op_id"] as? String ?? "") }
        #expect(replays.isEmpty)
        // Backoff from the old epoch was dropped, so the pin downloaded at once.
        #expect(try fixture.report(for: a)?["outcome"] as? String == "downloaded")
    }

    @Test func snapshotNotMatchingTheLastSyncWaitsForRecovery() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(206)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 2)]
        fixture.server.head = 2
        fixture.server.epoch = "ep-new"
        await fixture.library.reconcile()
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        #expect(fixture.server.reports.isEmpty)
        #expect(fixture.savedState().context == nil)
    }

    @Test func cursorExpiredOnTheDesiredReadStopsWithoutFileChanges() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(207)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 2)]
        fixture.server.beforeDesired = { _ in
            .init(statusCode: 410, body: Data(#"{"code":"cursor_expired","reason":"epoch_changed"}"#.utf8))
        }
        await fixture.library.reconcile()
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        #expect(fixture.server.reports.isEmpty)
    }

    @Test func tenantChangeForgetsTheOldTenant() {
        var state = ShpindexDeviceLibraryState()
        state.adoptSnapshot(context: .init(epoch: "e", tenantID: "t1"), headRev: 3, intents: ["a": .init(state: .pinned, rev: 3, removed: false)])
        state.reportedPresent = ["a"]
        state.registeredContext = .init(epoch: "e", tenantID: "t1")
        state.adoptSnapshot(context: .init(epoch: "e", tenantID: "t2"), headRev: 1, intents: [:])
        #expect(state.intents.isEmpty)
        #expect(state.reportedPresent.isEmpty)
        #expect(state.registeredContext == nil)
        #expect(state.headRev == 1)
    }

    // MARK: - Pins

    @Test func pinningAMissingBookDownloadsVerifiesAndReports() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(208)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 11)]
        fixture.server.head = 11

        await fixture.library.reconcile()

        #expect(fixture.server.requests.contains { $0.url.path == "/v1/books/\(a.bookID)/file" })
        let books = try await fixture.store.fetchAllLibraryBooks()
        #expect(books.contains { $0.fingerprintKey == a.key && $0.isReadable })
        let holding = try #require(try await fixture.store.shpindexDeviceLibraryHoldings()[a.bookID])
        #expect(holding.isPresent)
        // Capability registration comes first, as an empty self-report.
        let first = try #require(fixture.server.reports.first)
        #expect((first["items"] as? [Any])?.isEmpty == true)
        #expect(first["epoch"] as? String == "ep1")
        #expect(first["tenant_id"] as? String == LibraryServer.tenant)
        let report = try #require(try fixture.report(for: a))
        #expect(report["present"] as? Bool == true)
        #expect(report["file_sha256"] as? String == a.sha)
        #expect(report["desired_rev"] as? Int == 11)
        #expect(report["reason"] is NSNull)
        #expect(fixture.server.requests.filter { $0.url.path.hasPrefix("/v1/devices") }
            .allSatisfy { $0.headers["Authorization"] == "Bearer secret-token" })
    }

    @Test func pinningAPresentBookReportsObservedWithoutDownloading() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(209)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 4)]
        fixture.server.head = 4

        await fixture.library.reconcile()

        #expect(!fixture.server.requests.contains { $0.url.path.hasPrefix("/v1/books/") })
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "observed")
        #expect(report["present"] as? Bool == true)
        #expect(report["file_sha256"] as? String == a.sha)
        #expect(report["desired_rev"] as? Int == 4)
    }

    @Test func pinningASoftRemovedBookReportsBookRemoved() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(210)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 4, removed: true)]
        fixture.server.head = 4
        await fixture.library.reconcile()
        #expect(!fixture.server.requests.contains { $0.url.path.hasPrefix("/v1/books/") })
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "failed")
        #expect(report["reason"] as? String == "book_removed")
        #expect(report["present"] as? Bool == false)
    }

    @Test func checksumMismatchIsReportedAndNothingIsInstalled() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(211)
        fixture.server.shelves = [a]
        fixture.server.corruptFiles = true
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 6)]
        fixture.server.head = 6

        await fixture.library.reconcile()

        let books = try await fixture.store.fetchAllLibraryBooks()
        #expect(!books.contains { $0.fingerprintKey == a.key })
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "failed")
        #expect(report["reason"] as? String == "checksum_mismatch")
        #expect(report["present"] as? Bool == false)
        #expect(report["file_sha256"] is NSNull)
        #expect(fixture.savedState().failures[a.bookID]?.attempts == 1)
    }

    @Test func downloadFailureIsReportedAndBacksOff() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(212)
        fixture.server.shelves = [a]
        fixture.server.fileFailure = URLError(.networkConnectionLost)
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 9)]
        fixture.server.head = 9

        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 1)
        #expect(try fixture.report(for: a)?["reason"] as? String == "network_error")

        // An immediate foreground does not retry, and does not overwrite the failure report.
        fixture.server.reports = []
        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 1)
        #expect(try fixture.report(for: a) == nil)

        // After the backoff it retries once, then backs off twice as long.
        fixture.clock.advance(by: ShpindexDeviceLibraryState.firstRetryDelay + 1)
        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 2)
        let failure = try #require(fixture.savedState().failures[a.bookID])
        #expect(failure.attempts == 2)
        #expect(failure.retryAt == fixture.clock.now.addingTimeInterval(ShpindexDeviceLibraryState.firstRetryDelay * 2))

        // A new intent revision is tried at once.
        fixture.server.intents[a.bookID] = .init(state: "pinned", rev: 13)
        fixture.server.head = 13
        fixture.server.fileFailure = nil
        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 3)
        #expect(try fixture.report(for: a)?["outcome"] as? String == "downloaded")
        #expect(fixture.savedState().failures[a.bookID] == nil)
    }

    @Test func noSpaceIsReportedWithoutDownloading() async throws {
        let fixture = try await LibraryFixture(space: 1024)
        defer { fixture.cleanUp() }
        let a = Shelf(213)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 2)]
        fixture.server.head = 2
        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 0)
        #expect(try fixture.report(for: a)?["reason"] as? String == "storage_full")
    }

    // MARK: - Evictions

    @Test func evictingRemovesTheFileAndKeepsEverythingElse() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(214)
        try await fixture.holdLinked(a)
        let fingerprint = try #require(a.fingerprint)
        let locator = try #require(Locator.validated(
            bookFingerprint: fingerprint, charOffsetUTF16: 5, charRangeStartUTF16: 5, charRangeEndUTF16: 9
        ))
        _ = try await fixture.store.addHighlight(locator: locator, selectedText: "book", color: "yellow", note: "kept", toBookWithKey: a.key)
        try await fixture.store.savePosition(bookFingerprintKey: a.key, locator: locator, deviceId: "phone")
        try fixture.acknowledgeLocalChanges()
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 21)]
        fixture.server.head = 21

        await fixture.library.reconcile()

        #expect(!FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .remoteOnly)
        #expect(!book.isReadable)
        // Still linked, so it can be pinned again and the annotations follow it.
        #expect(try await fixture.store.shpindexDeviceLibraryHoldings()[a.bookID] != nil)
        #expect(!fixture.server.requests.contains { $0.method == "DELETE" })
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "evicted")
        #expect(report["present"] as? Bool == false)
        #expect(report["desired_rev"] as? Int == 21)

        // Already absent on the next pass: observed, nothing deleted again.
        fixture.server.reports = []
        await fixture.library.reconcile()
        #expect(try fixture.report(for: a)?["outcome"] as? String == "observed")
    }

    // MARK: - Tap download (task 0128)

    @Test func tapDownloadFailureAfterImportRestoresRemoteOnly() async throws {
        let fixture = try await LibraryFixture(importsWrongBytes: true)
        defer { fixture.cleanUp() }
        let a = Shelf(260)
        try await fixture.holdLinked(a)
        fixture.server.shelves = [a]
        // The book is on the server only: no file here, so the tap has to download it.
        try await fixture.store.setBookFileState(fingerprintKey: a.key, newState: .remoteOnly)
        try? FileManager.default.removeItem(at: a.sandboxURL)

        let outcome = await fixture.library.downloadBook(fingerprintKey: a.key)

        #expect(outcome == .failed)
        // The importer saved `.local` before the later steps failed; the row went back.
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .remoteOnly)
        #expect(!FileManager.default.fileExists(atPath: a.sandboxURL.path))
    }

    @Test func sheetTapDuringALibraryTapTransferWaitsInsteadOfOpeningTheTransientCopy() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(262)
        try await fixture.holdLinked(a)   // a readable `.local` copy, as the importer leaves it mid-link
        fixture.server.shelves = [a]
        let library = fixture.library!
        let client = ShpindexLibraryClient(sync: fixture.coordinator, cacheRoot: library.cacheRoot)
        let book = try #require(try await client.book(id: a.id))
        let sheet = ShpindexLibraryModel(client: client, store: library.store, importer: library.importer)

        sheet.isVisible = true
        await sheet.restore([])   // loads the sheet's local snapshot, queues nothing
        // The transient copy looks readable to the sheet, so only the gate check keeps it from opening.
        #expect(sheet.readableCopy(of: book) != nil)
        // The gate stands for the library tap's transfer, suspended before verify and link finish.
        await ShpindexTransferGate.shared.acquire(a.bookID)
        await sheet.select(book)
        #expect(sheet.bookToOpen == nil)
        #expect(sheet.downloads.contains { $0.id == a.id })

        ShpindexTransferGate.shared.release(a.bookID)
        await sheet.waitForDownloads()
        #expect(sheet.bookToOpen?.fingerprintKey == a.key)
    }

    @Test func sheetTapQueuedBehindATapTransferThatRollsBackDownloadsForReal() async throws {
        let fixture = try await LibraryFixture(importsWrongBytes: true)
        defer { fixture.cleanUp() }
        let a = Shelf(263)
        try await fixture.holdLinked(a)
        fixture.server.shelves = [a]
        let library = fixture.library!
        let client = ShpindexLibraryClient(sync: fixture.coordinator, cacheRoot: library.cacheRoot)
        let book = try #require(try await client.book(id: a.id))
        let sheet = ShpindexLibraryModel(client: client, store: library.store, importer: library.importer)
        sheet.isVisible = true
        await sheet.restore([])
        #expect(sheet.readableCopy(of: book) != nil)

        await ShpindexTransferGate.shared.acquire(a.bookID)
        await sheet.select(book)
        #expect(sheet.bookToOpen == nil)
        // The tap's transfer fails: its rollback puts the row back to `.remoteOnly` and drops the file.
        try await fixture.store.setBookFileState(fingerprintKey: a.key, newState: .remoteOnly)
        try? FileManager.default.removeItem(at: a.sandboxURL)
        ShpindexTransferGate.shared.release(a.bookID)
        await sheet.waitForDownloads()

        // The sheet never opened the rolled-back copy; it ran its own download (which fails on these bytes).
        #expect(sheet.bookToOpen == nil)
        #expect(sheet.downloads.contains { $0.id == a.id })
    }

    @Test func sheetDownloadWaitingOnAFailingTapDoesNotAcceptTheTransientCopy() async throws {
        let fixture = try await LibraryFixture(importsWrongBytes: true)
        defer { fixture.cleanUp() }
        let a = Shelf(261)
        try await fixture.holdLinked(a)
        fixture.server.shelves = [a]
        try await fixture.store.setBookFileState(fingerprintKey: a.key, newState: .remoteOnly)
        try? FileManager.default.removeItem(at: a.sandboxURL)
        let library = fixture.library!
        let client = ShpindexLibraryClient(sync: fixture.coordinator, cacheRoot: library.cacheRoot)
        let book = try #require(try await client.book(id: a.id))
        let sheet = ShpindexLibraryModel(client: client, store: library.store, importer: library.importer)

        // Hold the gate so the tap queues first and the sheet queues behind it.
        await ShpindexTransferGate.shared.acquire(a.bookID)
        let tap = Task { await library.downloadBook(fingerprintKey: a.key) }
        for _ in 0..<200 { await Task.yield() }
        let sheetStart = Task { await sheet.select(book); await sheet.waitForDownloads() }
        for _ in 0..<200 { await Task.yield() }
        ShpindexTransferGate.shared.release(a.bookID)

        #expect(await tap.value == .failed)
        await sheetStart.value
        // The sheet did not take the tap's transient `.local` row as a finished download: it ran
        // its own import, which also fails on these bytes.
        #expect(sheet.downloads.contains { $0.id == a.id })
    }

    // MARK: - Remove download (task 0125)

    @Test func removeDownloadKeepsReadingDataAndPostsEvicted() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(250)
        try await fixture.holdLinked(a)
        let fingerprint = try #require(a.fingerprint)
        let locator = try #require(Locator.validated(
            bookFingerprint: fingerprint, charOffsetUTF16: 5, charRangeStartUTF16: 5, charRangeEndUTF16: 9
        ))
        _ = try await fixture.store.addHighlight(locator: locator, selectedText: "book", color: "yellow", note: "kept", toBookWithKey: a.key)
        try await fixture.store.savePosition(bookFingerprintKey: a.key, locator: locator, deviceId: "phone")
        _ = try await fixture.store.addBookmark(locator: locator, title: "mark", toBookWithKey: a.key)
        // The server has acknowledged them, so the removal is allowed (§21.6 safety check).
        try fixture.acknowledgeLocalChanges()
        let before = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(before.canRemoveDownload)

        let removed = await fixture.library.removeDownload(fingerprintKey: a.key)
        await fixture.library.requestReconcile()?.value

        #expect(removed)
        #expect(!FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .remoteOnly)
        #expect(!book.canRemoveDownload)
        func expectReadingDataKept() async throws {
            #expect(try await fixture.store.fetchHighlights(forBookWithKey: a.key).map(\.note) == ["kept"])
            #expect(try await fixture.store.loadPosition(bookFingerprintKey: a.key) != nil)
            #expect(try await fixture.store.fetchBookmarks(forBookWithKey: a.key).count == 1)
        }
        try await expectReadingDataKept()
        #expect(try await fixture.store.shpindexDeviceLibraryHoldings()[a.bookID] != nil)
        let item = try #require((fixture.server.intentPosts.first?["items"] as? [[String: Any]])?.first)
        #expect(item["book_id"] as? String == a.bookID)
        #expect(item["desired_state"] as? String == "evicted")
        #expect(!fixture.server.requests.contains { $0.method == "DELETE" })

        // Downloading it again (the server pins it) brings the file back; the reading data is untouched.
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 9)]
        fixture.server.head = 9
        await fixture.library.reconcile()
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        try await expectReadingDataKept()
    }

    @Test func removeDownloadKeepsTheFileWhenReadingDataIsUnsynced() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(260)
        try await fixture.holdLinked(a)
        let fingerprint = try #require(a.fingerprint)
        let locator = try #require(Locator.validated(
            bookFingerprint: fingerprint, charOffsetUTF16: 1, charRangeStartUTF16: 1, charRangeEndUTF16: 3
        ))
        _ = try await fixture.store.addHighlight(locator: locator, selectedText: "oo", color: "yellow", note: "kept", toBookWithKey: a.key)

        let removed = await fixture.library.removeDownload(fingerprintKey: a.key)

        #expect(!removed)
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .local)
        #expect(fixture.server.intentPosts.isEmpty)
        #expect(try await fixture.store.fetchHighlights(forBookWithKey: a.key).map(\.note) == ["kept"])
    }

    @Test func removeDownloadOutcomeNamesUnsyncedChangesAndAnOpenBook() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let unsynced = Shelf(261)
        let open = Shelf(262)
        try await fixture.holdLinked(unsynced)
        try await fixture.holdLinked(open)
        let fingerprint = try #require(unsynced.fingerprint)
        let locator = try #require(Locator.validated(
            bookFingerprint: fingerprint, charOffsetUTF16: 1, charRangeStartUTF16: 1, charRangeEndUTF16: 3
        ))
        _ = try await fixture.store.addHighlight(locator: locator, selectedText: "oo", color: "yellow", note: nil, toBookWithKey: unsynced.key)
        fixture.openBooks = [open.key]

        #expect(await fixture.library.removeDownloadOutcome(fingerprintKey: unsynced.key) == .unsyncedChanges)
        #expect(await fixture.library.removeDownloadOutcome(fingerprintKey: open.key) == .bookOpen)
    }

    @Test func removeDownloadKeepsTheFileWhenAPinIsQueuedMeanwhile() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(261)
        try await fixture.holdLinked(a)
        // The user taps download while the removal awaits its state write.
        var pinned = false
        fixture.library.manualActionTrigger = { [library = fixture.library!] in
            guard !pinned else { return }
            pinned = true
            library.recordManualPin(bookID: a.id)
        }
        // First action (the evicted intent) triggers the pin; the pin is queued before the file goes.
        let removed = await fixture.library.removeDownload(fingerprintKey: a.key)

        #expect(!removed)
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .local)
    }

    @Test func aManualIntentQueuedWhileAFlushPostIsInFlightWaitsForASync() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        fixture.coordinator.attachDeviceLibrary(fixture.library)
        fixture.library.manualActionTrigger = nil
        let a = Shelf(262)
        let b = Shelf(263)
        try await fixture.holdLinked(a)
        try await fixture.holdLinked(b)
        fixture.library.recordManualPin(bookID: a.id)
        await fixture.coordinator.requestSync(manual: true, reconcileLibrary: true)?.value
        while fixture.library.isRunning { await Task.yield() }
        fixture.server.intentPosts.removeAll()
        fixture.syncResult = .failure(URLError(.notConnectedToInternet))
        // Hold the POST for `a` in flight (suspended inside the transport) and act meanwhile.
        let reached = AsyncGate()
        let release = AsyncGate()
        fixture.server.beforeIntentPost = {
            await reached.open()
            await release.wait()
        }
        fixture.library.recordManualPin(bookID: a.id)
        let pass = Task { await fixture.library.reconcile() }
        await reached.wait()
        #expect(fixture.server.intentPosts.isEmpty)   // the POST is genuinely in flight
        fixture.library.recordManualPin(bookID: b.id)
        fixture.server.beforeIntentPost = nil
        await release.open()
        await pass.value

        let sentB = fixture.server.intentPosts.contains {
            (($0["items"] as? [[String: Any]]) ?? []).contains { $0["book_id"] as? String == b.bookID }
        }
        #expect(!sentB)
        #expect(fixture.savedState().manualIntents.contains { $0.bookID == b.bookID })
    }

    @Test func aManualIntentQueuedAfterAPassIsScheduledButBeforeItStartsWaitsForASync() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        fixture.coordinator.attachDeviceLibrary(fixture.library)
        fixture.library.manualActionTrigger = nil
        let a = Shelf(264)
        try await fixture.holdLinked(a)
        fixture.syncResult = .failure(URLError(.notConnectedToInternet))

        // A pass is scheduled (as after a sync) but has not run: no activePass yet.
        let scheduled = try #require(fixture.library.requestReconcile())
        fixture.library.recordManualPin(bookID: a.id)
        await scheduled.value

        #expect(fixture.server.intentPosts.isEmpty)
        #expect(fixture.savedState().manualIntents.count == 1)

        fixture.syncResult = .success(())
        await fixture.coordinator.requestSync(manual: true, reconcileLibrary: true)?.value
        while fixture.library.isRunning { await Task.yield() }
        #expect(fixture.server.intentPosts.count == 1)
    }

    @Test func removeDownloadRefusesAnOpenBookAndALocalOnlyBook() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let open = Shelf(251)
        let local = Shelf(252)
        try await fixture.holdLinked(open)
        try await fixture.holdLocalOnlyCopy(local)
        fixture.openBooks = [open.key]

        #expect(await fixture.library.removeDownload(fingerprintKey: open.key) == false)
        #expect(await fixture.library.removeDownload(fingerprintKey: local.key) == false)

        #expect(FileManager.default.fileExists(atPath: open.sandboxURL.path))
        #expect(FileManager.default.fileExists(atPath: local.sandboxURL.path))
        let items = try await fixture.store.fetchAllLibraryBooks()
        #expect(items.first { $0.fingerprintKey == local.key }?.canRemoveDownload == false)
        #expect(fixture.savedState().manualIntents.isEmpty)
    }

    @Test func removeDownloadKeepsTheFileWhenTheIntentCannotBeSaved() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(255)
        try await fixture.holdLinked(a)
        // A file where the state directory should be: the state store cannot open.
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data().write(to: fixture.directory.appending(path: "state"))

        #expect(await fixture.library.removeDownload(fingerprintKey: a.key) == false)

        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .local)
        #expect(fixture.server.intentPosts.isEmpty)
    }

    @Test func deleteStillRemovesTheBookAndItsReadingData() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(253)
        try await fixture.holdLinked(a)
        let fingerprint = try #require(a.fingerprint)
        let locator = try #require(Locator.validated(
            bookFingerprint: fingerprint, charOffsetUTF16: 5, charRangeStartUTF16: 5, charRangeEndUTF16: 9
        ))
        _ = try await fixture.store.addHighlight(locator: locator, selectedText: "book", color: "yellow", note: nil, toBookWithKey: a.key)

        try await fixture.store.deleteBook(fingerprintKey: a.key)

        #expect(try await fixture.store.fetchAllLibraryBooks().isEmpty)
        #expect(try await fixture.store.fetchHighlights(forBookWithKey: a.key).isEmpty)
    }

    // MARK: - Manual intents wait for sync (task 0125)

    @Test func aManualIntentQueuedDuringAPassIsNotSentBeforeASyncSucceeds() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        fixture.coordinator.attachDeviceLibrary(fixture.library)
        fixture.library.manualActionTrigger = nil   // route through the ordinary sync, as in the app
        let a = Shelf(254)
        try await fixture.holdLinked(a)
        fixture.syncResult = .failure(URLError(.notConnectedToInternet))
        var queued = false
        fixture.server.beforeDesired = { [library = fixture.library!] _ in
            if !queued {
                queued = true
                library.recordManualPin(bookID: a.id)   // the pass is active; its ordinary sync fails
            }
            return nil
        }

        await fixture.library.reconcile()

        #expect(queued)
        #expect(fixture.server.intentPosts.isEmpty)
        #expect(fixture.savedState().manualIntents.count == 1)

        // Once a sync succeeds, the next pass sends it.
        fixture.server.beforeDesired = nil
        fixture.syncResult = .success(())
        await fixture.coordinator.requestSync(manual: true, reconcileLibrary: true)?.value
        while fixture.library.isRunning { await Task.yield() }
        #expect(fixture.server.intentPosts.count == 1)
        #expect(fixture.savedState().manualIntents.isEmpty)
    }

    @Test func evictingAnOpenBookIsDeferred() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(215)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 3)]
        fixture.server.head = 3
        fixture.openBooks = [a.key]

        await fixture.library.reconcile()

        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.isReadable)
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "skipped")
        #expect(report["reason"] as? String == "book_in_use")
        #expect(report["present"] as? Bool == true)

        // Closed: the next pass evicts it.
        fixture.openBooks = []
        fixture.server.reports = []
        await fixture.library.reconcile()
        #expect(!FileManager.default.fileExists(atPath: a.sandboxURL.path))
        #expect(try fixture.report(for: a)?["outcome"] as? String == "evicted")
    }

    @Test func evictingABookWithUnsyncedChangesIsSkipped() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(216)
        try await fixture.holdLinked(a)
        let fingerprint = try #require(a.fingerprint)
        let locator = try #require(Locator.validated(
            bookFingerprint: fingerprint, charOffsetUTF16: 1, charRangeStartUTF16: 1, charRangeEndUTF16: 3
        ))
        // A highlight the server has not acknowledged yet.
        _ = try await fixture.store.addHighlight(locator: locator, selectedText: "oo", color: "yellow", note: nil, toBookWithKey: a.key)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 3)]
        fixture.server.head = 3

        await fixture.library.reconcile()

        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let report = try #require(try fixture.report(for: a))
        #expect(report["reason"] as? String == "unsynced_data")
        #expect(report["present"] as? Bool == true)
    }

    // MARK: - Reports

    @Test func reportsAreIdempotentAcrossRetries() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(217)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 4)]
        fixture.server.head = 4
        // Registration succeeds; the observation's response is lost.
        fixture.server.reportResponder = { items in
            items.isEmpty ? nil : .init(statusCode: 503)
        }
        await fixture.library.reconcile()
        let lost = try #require(try fixture.report(for: a))
        #expect(fixture.savedState().outbox.count == 1)

        fixture.server.reportResponder = nil
        fixture.server.reports = []
        await fixture.library.reconcile()

        // The outbox goes first, unchanged: same op id and sequence.
        let resent = try #require(fixture.server.reports.first?["items"] as? [[String: Any]]).first
        #expect(resent?["op_id"] as? String == lost["op_id"] as? String)
        #expect(resent?["observation_seq"] as? Int64 == lost["observation_seq"] as? Int64)
        // A fresh observation of the same book gets a new op id and a higher sequence.
        let fresh = try #require(fixture.server.reportItems(for: a).last)
        #expect(fresh["op_id"] as? String != lost["op_id"] as? String)
        #expect((fresh["observation_seq"] as? Int64 ?? 0) > (lost["observation_seq"] as? Int64 ?? 0))
        #expect(fixture.savedState().outbox.isEmpty)
    }

    @Test func aStaleObservationConflictRaisesTheCounter() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(218)
        try await fixture.holdLinked(a)
        let serverSeq: Int64 = 9_000_000_000_000
        fixture.server.resultFor = { item in
            ["op_id": item["op_id"] ?? NSNull(), "book_id": item["book_id"] ?? NSNull(), "status": "conflict",
             "observation_seq": serverSeq]
        }
        await fixture.library.reconcile()
        #expect(fixture.savedState().lastObservationSeq >= serverSeq)
    }

    @Test func observationSequenceNeverRegresses() {
        var state = ShpindexDeviceLibraryState()
        let now = Date(timeIntervalSince1970: 1_000)
        let first = state.nextObservationSeq(now: now)
        let second = state.nextObservationSeq(now: now)
        let earlier = state.nextObservationSeq(now: now.addingTimeInterval(-500))
        #expect(first == 1_000_000)
        #expect(second == first + 1)
        #expect(earlier == second + 1)
    }

    @Test func reportItemsEncodeEveryField() throws {
        let item = ShpindexReportItem(
            opID: UUID(uuidString: "B0010000-0000-4000-8000-000000000000")!, bookID: "8c1d", observationSeq: 12,
            present: false, fileSHA256: nil, desiredRev: 0, outcome: .observed, reason: nil
        )
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        #expect(Set(json.keys) == ["op_id", "book_id", "observation_seq", "present", "file_sha256", "desired_rev", "outcome", "reason"])
        #expect(json["op_id"] as? String == "b0010000-0000-4000-8000-000000000000")
        #expect(json["file_sha256"] is NSNull)
        #expect(json["reason"] is NSNull)
    }

    // MARK: - Review fixes (PR #116)

    @Test func evictingALocalOnlyCopyReportsItsRealPresence() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(219)
        try await fixture.holdLocalOnlyCopy(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 5)]
        fixture.server.head = 5
        await fixture.library.reconcile()
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "skipped")
        #expect(report["reason"] as? String == "local_only")
        // Not the server's EPUB, so not `present` (§21.5), and never a fake eviction.
        #expect(report["present"] as? Bool == false)
        #expect(report["file_sha256"] is NSNull)
    }

    @Test func batchesNameEachBookOnce() {
        let context = ShpindexLibraryContext(epoch: "ep1", tenantID: LibraryServer.tenant)
        func entry(_ book: String, _ seq: Int64) -> ShpindexDeviceLibraryState.PendingReport {
            .init(context: context, item: .init(
                opID: UUID(), bookID: book, observationSeq: seq, present: false, fileSHA256: nil,
                desiredRev: 0, outcome: .observed, reason: nil
            ))
        }
        let outbox = [entry("a", 1), entry("b", 2), entry("a", 3)]
        let batch = ShpindexDeviceLibraryPass.nextBatch(outbox, context: context)
        #expect(batch.map(\.item.observationSeq) == [1, 2])
    }

    @Test func outboxWithTwoReportsForOneBookIsSentWithoutDuplicates() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(220)
        try await fixture.holdLinked(a)
        let context = ShpindexLibraryContext(epoch: "ep1", tenantID: LibraryServer.tenant)
        var state = ShpindexDeviceLibraryState()
        state.lastObservationSeq = 2
        for seq: Int64 in [1, 2] {
            state.outbox.append(.init(context: context, item: .init(
                opID: UUID(), bookID: a.bookID, observationSeq: seq, present: true, fileSHA256: a.sha,
                desiredRev: 0, outcome: .observed, reason: nil
            )))
        }
        try fixture.saveState(state)
        await fixture.library.reconcile()
        for report in fixture.server.reports {
            let books = (report["items"] as? [[String: Any]] ?? []).compactMap { $0["book_id"] as? String }
            #expect(Set(books).count == books.count)
        }
        // Both old ops were delivered in order, then the fresh baseline.
        let seqs = fixture.server.reportItems(for: a).compactMap { $0["observation_seq"] as? Int64 }
        #expect(Array(seqs.prefix(2)) == [1, 2])
        #expect(seqs.count == 3)
        #expect(fixture.savedState().outbox.isEmpty)
    }

    @Test func aRevokedDeviceKeepsItsReportsInsteadOfDroppingThem() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(221)
        try await fixture.holdLinked(a)
        fixture.server.reportResponder = { items in
            items.isEmpty ? nil : .init(statusCode: 410, body: Data(#"{"code":"gone","status":410}"#.utf8))
        }
        await fixture.library.reconcile()
        // `410 gone` is not an epoch change: the observation stays queued, not dropped.
        #expect(fixture.savedState().outbox.count == 1)
        #expect(fixture.savedState().context?.epoch == "ep1")
    }

    @Test func goneOnTheDesiredReadIsNotAnEpochChange() {
        let gone = ShpindexHTTPResponse(statusCode: 410, body: Data(#"{"code":"gone"}"#.utf8))
        let epoch = ShpindexHTTPResponse(statusCode: 410, body: Data(#"{"code":"cursor_expired","reason":"epoch_changed"}"#.utf8))
        let tenant = ShpindexHTTPResponse(statusCode: 410, body: Data(#"{"code":"cursor_expired","reason":"tenant_changed"}"#.utf8))
        let pruned = ShpindexHTTPResponse(statusCode: 410, body: Data(#"{"code":"cursor_expired","reason":"pruned"}"#.utf8))
        #expect(ShpindexDeviceLibraryPass.goneError(gone) == .deviceGone)
        #expect(ShpindexDeviceLibraryPass.goneError(epoch) == .contextExpired)
        #expect(ShpindexDeviceLibraryPass.goneError(tenant) == .contextExpired)
        #expect(ShpindexDeviceLibraryPass.goneError(pruned) == .deviceGone)
        #expect(ShpindexDeviceLibraryPass.goneError(.init(statusCode: 410)) == .deviceGone)
    }

    // MARK: - Task 0122 follow-ups

    @Test func fileThatDoesNotMatchTheRecordIsNotLinkedOrReportedPresent() async throws {
        let fixture = try await LibraryFixture(importsWrongBytes: true)
        defer { fixture.cleanUp() }
        let a = Shelf(230)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 2)]
        fixture.server.head = 2

        await fixture.library.reconcile()

        // The imported bytes hash to something other than the list record said.
        #expect(try await fixture.store.shpindexDeviceLibraryHoldings()[a.bookID] == nil)
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "failed")
        #expect(report["reason"] as? String == "checksum_mismatch")
        #expect(report["present"] as? Bool == false)
        #expect(fixture.savedState().failures[a.bookID] != nil)
    }

    @Test func linkAndReportCarryTheHashOfTheFileOnDisk() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(231)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 2)]
        fixture.server.head = 2
        await fixture.library.reconcile()
        let holding = try #require(try await fixture.store.shpindexDeviceLibraryHoldings()[a.bookID])
        let disk = try Data(contentsOf: holding.fileURL)
        let diskSHA = SHA256.hash(data: disk).map { String(format: "%02x", $0) }.joined()
        #expect(holding.serverSHA256 == diskSHA)
        #expect(try fixture.report(for: a)?["file_sha256"] as? String == diskSHA)
    }

    @Test func aBookThatOpensWhileEvictionIsInFlightIsNeverDeleted() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(232)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 5)]
        fixture.server.head = 5
        // Closed at the first check; the reader opens during the file-state write that follows.
        fixture.opensAfterChecks = 1

        await fixture.library.reconcile()

        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .local)
        #expect(book.isReadable)
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "skipped")
        #expect(report["reason"] as? String == "book_in_use")
    }

    @Test func aRecordForAnotherBookIsNotInstalled() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(233), other = Shelf(234)
        fixture.server.shelves = [a]
        fixture.server.bookJSON = { _ in other.json }
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 3)]
        fixture.server.head = 3

        await fixture.library.reconcile()

        #expect(fixture.fileRequests(a) == 0)
        #expect(fixture.fileRequests(other) == 0)
        #expect(try await fixture.store.shpindexDeviceLibraryHoldings().isEmpty)
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "failed")
        #expect(report["reason"] as? String == "file_unavailable")
    }

    @Test func deviceGoneBacksOffUntilTheDelayPassesAndGrows() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(235)
        try await fixture.holdLinked(a)
        fixture.server.beforeDesired = { _ in .init(statusCode: 410, body: Data(#"{"code":"gone","status":410}"#.utf8)) }

        await fixture.library.reconcile()
        #expect(fixture.savedState().goneBackoff?.attempts == 1)
        let first = fixture.server.requests.count

        // Another foreground inside the delay: no request at all.
        fixture.clock.advance(by: ShpindexDeviceLibraryState.firstGoneDelay - 1)
        await fixture.library.reconcile()
        #expect(fixture.server.requests.count == first)

        // After the delay it tries once more, and the next delay doubles.
        fixture.clock.advance(by: 2)
        await fixture.library.reconcile()
        #expect(fixture.server.requests.count > first)
        let backoff = try #require(fixture.savedState().goneBackoff)
        #expect(backoff.attempts == 2)
        #expect(backoff.retryAt.timeIntervalSince(fixture.clock.now) == ShpindexDeviceLibraryState.firstGoneDelay * 2)

        // A device that answers again clears it.
        fixture.server.beforeDesired = nil
        fixture.clock.advance(by: ShpindexDeviceLibraryState.firstGoneDelay * 2 + 1)
        await fixture.library.reconcile()
        #expect(fixture.savedState().goneBackoff == nil)
    }

    @Test func downloadingFromTheSheetPostsPinnedBeforeReconciling() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(236)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 4)]
        fixture.server.head = 4

        fixture.library.recordManualPin(bookID: a.id)
        await fixture.library.requestReconcile()?.value

        let posts = fixture.server.intentPosts
        let item = try #require((posts.first?["items"] as? [[String: Any]])?.first)
        #expect(item["book_id"] as? String == a.bookID)
        #expect(item["desired_state"] as? String == "pinned")
        #expect(item["base_rev"] == nil)
        #expect(UUID(uuidString: item["op_id"] as? String ?? "") != nil)
        #expect(posts.first?["epoch"] as? String == "ep1")
        // The pin won over the earlier eviction: the file stays.
        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        #expect(fixture.savedState().manualIntents.isEmpty)
        // Posted after the device registered, and before the baseline report.
        #expect(fixture.server.events.firstIndex(of: "report-empty")! < fixture.server.events.firstIndex(of: "intent")!)
    }

    @Test func deletingAPinnedBookPostsEvictedAndItIsNotDownloadedAgain() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(237)
        fixture.server.shelves = [a]
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 6)]
        fixture.server.head = 6
        await fixture.library.reconcile()   // learns the pin, reports it held
        #expect(fixture.fileRequests(a) == 0)

        await fixture.library.recordLocalDelete(fingerprintKey: a.key)
        try await fixture.store.deleteBook(fingerprintKey: a.key)
        await fixture.library.requestReconcile()?.value

        let item = try #require((fixture.server.intentPosts.first?["items"] as? [[String: Any]])?.first)
        #expect(item["book_id"] as? String == a.bookID)
        #expect(item["desired_state"] as? String == "evicted")
        #expect(fixture.fileRequests(a) == 0)
        #expect(fixture.savedState().manualIntents.isEmpty)
        // A later foreground does not bring it back either.
        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 0)
        #expect(try await fixture.store.fetchAllLibraryBooks().isEmpty)
    }

    @Test func deletingALinkedBookPostsEvictedEvenWithoutAKnownPin() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(238)
        try await fixture.holdLinked(a)
        fixture.server.head = 1
        await fixture.library.reconcile()   // the phone never saw a pin for it
        await fixture.library.recordLocalDelete(fingerprintKey: a.key)
        await fixture.library.requestReconcile()?.value
        let item = try #require((fixture.server.intentPosts.first?["items"] as? [[String: Any]])?.first)
        #expect(item["desired_state"] as? String == "evicted")
    }

    @Test func deletingABookWithAnUnsentPinReplacesThePin() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(240)
        try await fixture.holdLinked(a)
        fixture.library.manualActionTrigger = {}
        fixture.library.recordManualPin(bookID: a.id)
        await fixture.library.recordLocalDelete(fingerprintKey: a.key)
        let queued = fixture.savedState().manualIntents
        #expect(queued.map(\.state) == [.evicted])
    }

    @Test func aPinQueuedWhileAnEvictionIsInFlightKeepsTheFile() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(241)
        try await fixture.holdLinked(a)
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 5)]
        fixture.server.head = 5
        fixture.library.manualActionTrigger = {}
        fixture.onOpenCheck = { [unowned fixture] in
            fixture.onOpenCheck = nil
            fixture.library.recordManualPin(bookID: a.id)
        }

        await fixture.library.reconcile()

        #expect(FileManager.default.fileExists(atPath: a.sandboxURL.path))
        let book = try #require(try await fixture.store.fetchAllLibraryBooks().first { $0.fingerprintKey == a.key })
        #expect(book.fileState == .local)
        #expect(fixture.savedState().manualIntents.map(\.state) == [.pinned])
    }

    /// Task 0218: a timeout or no route to the server keeps the queued manual intent and the
    /// report outbox; the next pass, once the server is back, sends both.
    @Test(arguments: [URLError.Code.timedOut, .cannotConnectToHost])
    func anUnreachableServerKeepsIntentsAndReportsForTheNextPass(code: URLError.Code) async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(271)
        let b = Shelf(272)
        try await fixture.holdLinked(a)
        fixture.server.shelves = [b]
        fixture.server.intents = [b.bookID: .init(state: "pinned", rev: 1)]
        fixture.server.head = 1
        fixture.server.fileFailure = URLError(.notConnectedToInternet)
        fixture.server.reportResponder = { items in items.isEmpty ? nil : .init(statusCode: 503) }
        fixture.library.manualActionTrigger = {}
        await fixture.library.reconcile()   // context, and a failure report for `b` left in the outbox
        #expect(fixture.savedState().outbox.count == 1)

        var state = fixture.savedState()
        state.queueManualIntent(bookID: a.bookID, state: .pinned, now: fixture.clock.now)
        try fixture.saveState(state)
        fixture.server.networkFailure = URLError(code)
        await fixture.library.reconcile()
        #expect(fixture.savedState().manualIntents.count == 1)
        #expect(fixture.savedState().outbox.count == 1)
        #expect(fixture.server.intentPosts.isEmpty)

        fixture.server.networkFailure = nil
        fixture.server.reportResponder = nil
        fixture.server.reports = []
        await fixture.library.reconcile()
        #expect(fixture.savedState().manualIntents.isEmpty)
        #expect(fixture.server.intentPosts.contains {
            (($0["items"] as? [[String: Any]]) ?? []).contains { $0["book_id"] as? String == a.bookID }
        })
        #expect(!fixture.server.reportItems(for: b).isEmpty)
    }

    @Test func theContextBindingIsSavedBeforeTheFirstSend() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(242)
        try await fixture.holdLinked(a)
        fixture.server.head = 1
        fixture.library.manualActionTrigger = {}
        await fixture.library.reconcile()   // establishes the library context
        var state = fixture.savedState()
        state.queueManualIntent(bookID: a.bookID, state: .pinned, now: fixture.clock.now)
        state.manualIntents[0].context = nil   // queued before any read: unbound
        try fixture.saveState(state)
        fixture.server.failIntentPosts = true
        await fixture.library.reconcile()
        let kept = fixture.savedState().manualIntents
        #expect(kept.count == 1)
        #expect(kept.first?.context != nil)
    }

    @Test func anIntentOlderThanTheDedupeWindowIsDroppedNotResent() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(243)
        try await fixture.holdLinked(a)
        fixture.server.head = 1
        fixture.library.manualActionTrigger = {}
        await fixture.library.reconcile()
        var state = fixture.savedState()
        state.queueManualIntent(bookID: a.bookID, state: .pinned, now: fixture.clock.now)
        try fixture.saveState(state)
        fixture.clock.advance(by: ShpindexDeviceLibraryState.manualIntentLifetime + 1)
        await fixture.library.reconcile()
        #expect(fixture.server.intentPosts.isEmpty)
        #expect(fixture.savedState().manualIntents.isEmpty)
    }

    @Test func deletingABookTheSnapshotCallsEvictedStillPostsEvicted() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(244)
        try await fixture.holdLinked(a)
        // The cached snapshot says evicted, but a pin may have landed since.
        fixture.server.intents = [a.bookID: .init(state: "evicted", rev: 3)]
        fixture.server.head = 3
        fixture.library.manualActionTrigger = {}
        await fixture.library.reconcile()
        await fixture.library.recordLocalDelete(fingerprintKey: a.key)
        let first = try #require(fixture.savedState().manualIntents.first)
        #expect(first.state == .evicted)
        // A second delete keeps the unacknowledged one (same op_id).
        await fixture.library.recordLocalDelete(fingerprintKey: a.key)
        #expect(fixture.savedState().manualIntents.map(\.opID) == [first.opID])
    }

    @Test func anIntentWithoutATimeStartsItsLifetimeOnLoadInsteadOfNeverExpiring() {
        var state = ShpindexDeviceLibraryState()
        state.manualIntents = [.init(opID: UUID(), bookID: "b", state: .pinned, context: nil, queuedAt: nil)]
        let start = Date(timeIntervalSince1970: 1_000_000)
        let stamped = state.dropStaleManualIntents(now: start)
        #expect(stamped)
        #expect(state.manualIntents.count == 1)
        #expect(state.manualIntents[0].queuedAt == start)
        let early = state.dropStaleManualIntents(now: start.addingTimeInterval(1000))
        #expect(!early)
        let late = state.dropStaleManualIntents(now: start.addingTimeInterval(ShpindexDeviceLibraryState.manualIntentLifetime + 1))
        #expect(late)
        #expect(state.manualIntents.isEmpty)
    }

    @Test func aManualIntentFromAnOlderEpochIsNeverReplayed() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(239)
        try await fixture.holdLinked(a)
        fixture.server.head = 1
        await fixture.library.reconcile()
        var state = fixture.savedState()
        state.queueManualIntent(bookID: a.bookID, state: .pinned)
        try fixture.saveState(state)
        // The server restored a backup: §9 recovery ran, new epoch.
        try await fixture.setSyncContext(epoch: "ep2")
        fixture.server.epoch = "ep2"
        await fixture.library.reconcile()
        #expect(fixture.server.intentPosts.isEmpty)
        #expect(fixture.savedState().manualIntents.isEmpty)
    }

    @Test func unreadableFreeSpaceFailsClosed() async throws {
        let fixture = try await LibraryFixture(space: nil)
        defer { fixture.cleanUp() }
        let a = Shelf(222)
        fixture.server.shelves = [a]
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 2)]
        fixture.server.head = 2
        await fixture.library.reconcile()
        #expect(fixture.fileRequests(a) == 0)
        #expect(try fixture.report(for: a)?["reason"] as? String == "storage_full")
    }

    @Test func anOversizedContentLengthIsRefused() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        let a = Shelf(223)
        fixture.server.shelves = [a]
        fixture.server.contentLength = String(a.body.count + 1)
        fixture.server.intents = [a.bookID: .init(state: "pinned", rev: 2)]
        fixture.server.head = 2
        await fixture.library.reconcile()
        let books = try await fixture.store.fetchAllLibraryBooks()
        #expect(!books.contains { $0.fingerprintKey == a.key })
        let report = try #require(try fixture.report(for: a))
        #expect(report["outcome"] as? String == "failed")
        #expect(report["present"] as? Bool == false)
    }

    // MARK: - Capability and scheduling

    @Test func serverWithoutTheFeatureIsLeftAlone() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        fixture.server.features = []
        await fixture.library.reconcile()
        #expect(!fixture.server.requests.contains { $0.url.path.contains("/library") })
    }

    @Test func foregroundSyncRunsAPassOnlyAfterSuccess() async throws {
        let fixture = try await LibraryFixture()
        defer { fixture.cleanUp() }
        fixture.coordinator.attachDeviceLibrary(fixture.library)
        fixture.syncResult = .failure(URLError(.notConnectedToInternet))
        await fixture.coordinator.requestSync(reconcileLibrary: true)?.value
        #expect(!fixture.library.isRunning)
        #expect(!fixture.server.requests.contains { $0.url.path.contains("/library") })

        // The postponed foreground pass runs after the next successful sync.
        fixture.syncResult = .success(())
        await fixture.coordinator.requestSync(manual: true)?.value
        while fixture.library.isRunning { await Task.yield() }
        #expect(fixture.server.requests.contains { $0.url.path.hasSuffix("/library/desired") })

        // A sync with no launch or foreground behind it (an edit) starts no pass.
        fixture.server.requests = []
        await fixture.coordinator.requestSync(manual: true)?.value
        #expect(!fixture.library.isRunning)
        #expect(!fixture.server.requests.contains { $0.url.path.contains("/library") })
    }
}

// MARK: - Fixture

@MainActor
private final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(by seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@MainActor
private final class LibraryFixture {
    let server = LibraryServer()
    let tokens = MemoryTokens()
    let clock = TestClock()
    let directory = FileManager.default.temporaryDirectory.appending(path: "DeviceLibraryTests-\(UUID().uuidString)")
    var openBooks: Set<String> = []
    /// When set, `isBookOpen` reports closed this many times, then open (a reader opens mid-eviction).
    var opensAfterChecks: Int?
    /// Runs on every `isBookOpen` check (a manual action arriving mid-pass).
    var onOpenCheck: (@MainActor () -> Void)?
    var syncResult: Result<Void, any Error> = .success(())
    private(set) var coordinator: ShpindexSyncCoordinator!
    private(set) var library: ShpindexDeviceLibrary!
    private(set) var store: PersistenceActor!
    private var container: ModelContainer!
    private var shelves: [Shelf] = []

    init(space: Int64? = .max, importsWrongBytes: Bool = false) async throws {
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexDeviceLibraryTests.\(UUID())")!,
            tokens: tokens, transport: server,
            makeSync: { [weak self] _, _ in { try self?.syncResult.get() } }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        container = try ModelContainer(
            for: Schema(SchemaV18.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        store = PersistenceActor(modelContainer: container)
        let account = try #require(coordinator.account)
        _ = try await store.prepareInkSyncAccount(account.tokenKey, reset: false)
        try await setSyncContext(epoch: "ep1")
        let clock = clock
        library = ShpindexDeviceLibrary(
            sync: coordinator, store: store, importer: StubImporter(store: store, wrongBytes: importsWrongBytes),
            stateRoot: directory.appending(path: "state"), cacheRoot: directory.appending(path: "cache"),
            isBookOpen: { [weak self] key in
                guard let self else { return false }
                onOpenCheck?()
                if var left = opensAfterChecks {
                    if left > 0 { left -= 1; opensAfterChecks = left; return false }
                    return true
                }
                return openBooks.contains(key)
            },
            now: { clock.now },
            availableSpace: { space }
        )
        library.manualActionTrigger = { [weak library] in library?.requestReconcile() }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        Shelf.remove(shelves + server.shelves)
    }

    func setSyncContext(epoch: String) async throws {
        try await store.applyIncrementalSyncPull(InkPullChangeBatch(
            books: [], inkUpserts: [], annotationTombstones: [], cursor: "i:\(epoch):1",
            epoch: epoch, tenantId: LibraryServer.tenant, headRev: 1
        ))
    }

    /// A book on the phone, linked to its server copy.
    func holdLinked(_ shelf: Shelf) async throws {
        shelves.append(shelf)
        let fingerprint = try #require(shelf.fingerprint)
        try shelf.writeToSandbox()
        _ = try await store.insertBook(.init(
            fingerprintKey: shelf.key, title: "Book \(shelf.number)", author: nil, coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: .init(source: .shpindex, importedAt: Date(), originalURLBookmarkData: nil), addedAt: Date()
        ))
        let account = try #require(coordinator.account)
        try await store.linkShpindexLibraryBook(try shelf.book(), fingerprint: fingerprint, accountKey: account.tokenKey)
    }

    /// Links `shelf`'s server id to a local file whose bytes differ from the server EPUB.
    func holdLocalOnlyCopy(_ shelf: Shelf) async throws {
        shelves.append(shelf)
        let fingerprint = try #require(shelf.fingerprint)
        try shelf.writeToSandbox()
        _ = try await store.insertBook(.init(
            fingerprintKey: shelf.key, title: "Edited \(shelf.number)", author: nil, coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: .init(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil), addedAt: Date()
        ))
        let context = ModelContext(container)
        context.insert(ShpindexSyncedBook(
            bookId: shelf.bookID, fingerprintKey: shelf.key, fileSha256: String(repeating: "ab", count: 32), rev: 1
        ))
        try context.save()
    }

    func saveState(_ state: ShpindexDeviceLibraryState) throws {
        let account = try #require(coordinator.account)
        try ShpindexDeviceLibraryStateStore(
            accountKey: account.tokenKey, deviceID: account.deviceID, root: directory.appending(path: "state")
        ).save(state)
    }

    /// Marks every queued highlight, note, bookmark and position as acknowledged by the server.
    func acknowledgeLocalChanges() throws {
        let context = ModelContext(container)
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>()) {
            state.dirtyFields = ""
            state.serverRev = 1
        }
        for state in try context.fetch(FetchDescriptor<ShpindexPositionState>()) {
            state.pendingOpId = nil
            state.pendingLocatorData = nil
        }
        try context.save()
    }

    func savedState() -> ShpindexDeviceLibraryState {
        guard let account = coordinator.account,
              let store = try? ShpindexDeviceLibraryStateStore(
                accountKey: account.tokenKey, deviceID: account.deviceID, root: directory.appending(path: "state")
              ) else { return ShpindexDeviceLibraryState() }
        return store.load()
    }

    func report(for shelf: Shelf) throws -> [String: Any]? {
        server.reportItems(for: shelf).last
    }

    func fileRequests(_ shelf: Shelf) -> Int {
        server.requests.filter { $0.url.path == "/v1/books/\(shelf.bookID)/file" }.count
    }
}

/// A stub Shpindex server with the §21 routes, one device and one tenant.
@MainActor
private final class LibraryServer: ShpindexHTTPTransport {
    static let tenant = "9f1a0000-0000-4000-8000-000000000001"
    static let device = "2d732d1f-14aa-49ce-a7cd-e541ed450358"

    struct Intent {
        var state: String?
        var rev: Int64
        var removed = false
    }

    var requests: [ShpindexHTTPRequest] = []
    var features = ["device_library_management"]
    var epoch = "ep1"
    var staleEpochs: Set<String> = []
    var head: Int64 = 0
    var intents: [String: Intent] = [:]
    var pageSize = 100
    var beforeDesired: ((ShpindexHTTPRequest) -> ShpindexHTTPResponse?)?
    var reports: [[String: Any]] = []
    var reportStatus = 200
    var reportResponder: (([[String: Any]]) -> ShpindexHTTPResponse?)?
    var resultFor: (([String: Any]) -> [String: Any])?
    var shelves: [Shelf] = []
    var corruptFiles = false
    var fileFailure: (any Error)?
    var contentLength: String?
    var rejectDuplicateBooks = true
    var bookJSON: ((Shelf) -> String)?
    var failIntentPosts = false
    /// Task 0218: every device-library request throws this (a timeout, no route).
    var networkFailure: URLError?
    /// Awaited when an intent POST arrives, before it is answered: lets a test hold the POST in flight.
    var beforeIntentPost: (@MainActor () async -> Void)?
    var intentPosts: [[String: Any]] = []
    /// Order of report-empty (registration) and intent posts.
    var events: [String] = []
    private var supportsLibrary = false

    func reportItems(for shelf: Shelf) -> [[String: Any]] {
        reports.flatMap { ($0["items"] as? [[String: Any]]) ?? [] }.filter { $0["book_id"] as? String == shelf.bookID }
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        requests.append(request)
        let path = request.url.path
        if let networkFailure, path.hasPrefix("/v1/devices/") { throw networkFailure }
        switch path {
        case "/v1/server":
            return json(["name": "Index", "version": "1", "api_versions": ["v1"], "sync_protocol": 1,
                         "min_sync_protocol": 1, "limits": [String: Any](), "features": features])
        case "/v1/auth/login":
            return json(["token": "secret-token", "token_id": "c7633688-93de-41f6-a8dd-fbdbc94cd35e",
                         "device_id": Self.device,
                         "user": ["id": "c809b3b2-637d-499b-aa53-fa9d61a11214", "username": "reader"], "scopes": ["sync"]])
        case "/v1/devices/\(Self.device)/library/desired":
            if request.method == "POST" {
                await beforeIntentPost?()
                return postIntents(request)
            }
            if let early = beforeDesired?(request) { return early }
            return desired(request.query)
        case "/v1/devices/\(Self.device)/library/report":
            return report(request)
        default:
            if let shelf = shelves.first(where: { path == "/v1/books/\($0.bookID)" }) {
                return .init(statusCode: 200, body: Data((bookJSON?(shelf) ?? shelf.json).utf8))
            }
            return .init(statusCode: 404, body: Data(#"{"code":"not_found"}"#.utf8))
        }
    }

    func receive(_ request: ShpindexHTTPRequest, into receive: @escaping ShpindexStreamReceiver) async throws {
        guard let shelf = shelves.first(where: { request.url.path == "/v1/books/\($0.bookID)/file" }) else {
            let response = try await send(request)
            try await receive(.response(response))
            return
        }
        requests.append(request)
        if let fileFailure { throw fileFailure }
        var headers = ["ETag": "\"sha256:\(shelf.sha)\""]
        if let contentLength { headers["Content-Length"] = contentLength }
        try await receive(.response(.init(statusCode: 200, headers: headers)))
        var body = shelf.body
        if corruptFiles { body[0] ^= 0xFF }
        try await receive(.bytes(body))
    }

    private func desired(_ query: [String: String]) -> ShpindexHTTPResponse {
        let since = query["since_rev"].flatMap { Int64($0) }
        if let since, since > head {
            return .init(statusCode: 410, body: Data(#"{"code":"cursor_expired","reason":"epoch_changed"}"#.utf8))
        }
        let rows = intents.filter { since == nil || $0.value.rev > since! }.sorted { $0.key < $1.key }
        let start = query["page_token"].flatMap { Int($0.dropFirst("page:".count)) } ?? 0
        let page = rows.dropFirst(start).prefix(pageSize)
        let next: Any = start + page.count < rows.count ? "page:\(start + page.count)" : NSNull()
        return json([
            "device_id": Self.device, "tenant_id": Self.tenant, "epoch": epoch, "head_rev": head,
            "items": page.map { id, intent in
                ["book_id": id, "removed": intent.removed,
                 "desired": ["state": intent.state.map { $0 as Any } ?? NSNull(), "rev": intent.rev, "actor": "agent",
                             "actor_device_id": NSNull(), "actor_token_id": NSNull(), "updated_at": NSNull()]]
            },
            "next_page_token": next
        ])
    }

    private func report(_ request: ShpindexHTTPRequest) -> ShpindexHTTPResponse {
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let items = body["items"] as? [[String: Any]] ?? []
        reports.append(body)
        if items.isEmpty { events.append("report-empty") }
        supportsLibrary = true
        if let epoch = body["epoch"] as? String, staleEpochs.contains(epoch) {
            return .init(statusCode: 410, body: Data(#"{"code":"cursor_expired","reason":"epoch_changed"}"#.utf8))
        }
        // §21.4: a book may appear once per batch, else the whole request is rejected.
        let books = items.compactMap { $0["book_id"] as? String }
        if rejectDuplicateBooks, Set(books).count != books.count {
            return .init(statusCode: 422, body: Data(#"{"code":"validation_failed"}"#.utf8))
        }
        if let custom = reportResponder?(items) { return custom }
        guard reportStatus == 200 else { return .init(statusCode: reportStatus) }
        return json(["results": items.map { item in
            resultFor?(item) ?? ["op_id": item["op_id"] ?? NSNull(), "book_id": item["book_id"] ?? NSNull(),
                                 "status": "applied", "observation_seq": item["observation_seq"] ?? 0,
                                 "reported_at": "2026-12-10T00:00:00Z"]
        }])
    }

    /// §21.4 `POST …/library/desired`: needs a prior self-report; the newest accepted intent wins.
    private func postIntents(_ request: ShpindexHTTPRequest) -> ShpindexHTTPResponse {
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        if failIntentPosts { return .init(statusCode: 503, body: Data()) }
        guard supportsLibrary else {
            return .init(statusCode: 409, body: Data(#"{"code":"device_library_unsupported"}"#.utf8))
        }
        intentPosts.append(body)
        events.append("intent")
        var results: [[String: Any]] = []
        for item in body["items"] as? [[String: Any]] ?? [] {
            let id = item["book_id"] as? String ?? ""
            head += 1
            intents[id] = Intent(state: item["desired_state"] as? String, rev: head)
            results.append(["op_id": item["op_id"] ?? NSNull(), "book_id": id, "status": "applied"])
        }
        return json(["results": results, "head_rev": head])
    }

    private func json(_ object: Any) -> ShpindexHTTPResponse {
        .init(statusCode: 200, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}

private extension ShpindexHTTPRequest {
    var query: [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
    }
}

/// Stands in for `BookImporter`: copies the file into the sandbox and inserts the row.
private struct StubImporter: BookImporting {
    let store: PersistenceActor
    /// Stores bytes that do not hash to the record's key, as a changed server file would.
    var wrongBytes = false

    func importFile(at fileURL: URL, source: ImportSource, titleOverride: String?) async throws -> ImportResult {
        let data = try Data(contentsOf: fileURL)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fingerprint = try #require(DocumentFingerprint.validated(
            contentSHA256: hash, fileByteCount: Int64(data.count), format: .epub
        ))
        let sandbox = ImportedBookFileURL.resolve(fingerprintKey: fingerprint.canonicalKey, format: "epub")
        try FileManager.default.createDirectory(at: sandbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (wrongBytes ? data + Data("!".utf8) : data).write(to: sandbox)
        let provenance = ImportProvenance(source: source, importedAt: Date(), originalURLBookmarkData: nil)
        if try await store.findBook(byFingerprintKey: fingerprint.canonicalKey) != nil {
            try await store.setBookFileState(fingerprintKey: fingerprint.canonicalKey, newState: .local)
        } else {
            _ = try await store.insertBook(.init(
                fingerprintKey: fingerprint.canonicalKey, title: titleOverride ?? "Book", author: nil,
                coverImagePath: nil, fingerprint: fingerprint, provenance: provenance, addedAt: Date()
            ))
        }
        return ImportResult(
            fingerprintKey: fingerprint.canonicalKey, title: titleOverride ?? "Book", author: nil,
            fingerprint: fingerprint, provenance: provenance, isDuplicate: false
        )
    }
}

/// A tiny server book whose file body is unique to its number.
private struct Shelf: Sendable {
    let number: Int
    init(_ number: Int) { self.number = number }

    var id: UUID { UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0x07, UInt8(number % 256))) }
    var bookID: String { id.uuidString.lowercased() }
    var body: Data { Data("device-library-book-\(number)".utf8) }
    var sha: String { SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined() }
    var key: String { "epub:\(sha):\(body.count)" }
    var fingerprint: DocumentFingerprint? {
        .validated(contentSHA256: sha, fileByteCount: Int64(body.count), format: .epub)
    }
    var sandboxURL: URL { ImportedBookFileURL.resolve(fingerprintKey: key, format: "epub") }
    var json: String {
        #"{"id":"\#(bookID)","rev":1,"title":"Book \#(number)","file":{"sha256":"\#(sha)","size":\#(body.count),"fingerprint":"\#(key)"}}"#
    }

    func book() throws -> ShpindexLibraryBook {
        try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
    }

    func writeToSandbox() throws {
        try FileManager.default.createDirectory(at: sandboxURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: sandboxURL)
    }

    static func remove(_ items: [Shelf]) {
        for item in items { try? FileManager.default.removeItem(at: item.sandboxURL) }
    }
}

/// One-shot async latch for holding a stub transport call in flight.
private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func open() { isOpen = true; waiters.forEach { $0.resume() }; waiters = [] }
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
