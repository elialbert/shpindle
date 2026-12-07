// Purpose: Tests for LibraryBookItem's file-state helpers `isReadable` and
// `canShare`, which drive Share-menu visibility and the reader-open gate.

import Testing
import Foundation
@testable import vreader

@Suite("LibraryBookItem.fileState helpers — feature #47 WI-5")
struct LibraryBookItemFileStateTests {

    private func makeItem(fileState: BookFileState) -> LibraryBookItem {
        LibraryBookItem(
            fingerprintKey: "epub:abc:1024",
            title: "T",
            author: "A",
            coverImagePath: nil,
            format: "epub",
            fileByteCount: 1024,
            addedAt: Date(),
            lastOpenedAt: nil,
            isFavorite: false,
            totalReadingSeconds: 0,
            lastReadAt: nil,
            averagePagesPerHour: nil,
            averageWordsPerMinute: nil,
            fileState: fileState
        )
    }

    // MARK: - isReadable

    @Test func isReadable_trueOnlyForLocal() {
        #expect(makeItem(fileState: .local).isReadable)
        #expect(makeItem(fileState: .remoteOnly).isReadable == false)
        #expect(makeItem(fileState: .downloading).isReadable == false)
        #expect(makeItem(fileState: .failed).isReadable == false)
        #expect(makeItem(fileState: .missingRemote).isReadable == false)
    }

    // MARK: - canShare

    @Test func canShare_mirrorsIsReadable() {
        // Sharing requires bytes — only `.local` rows can be shared.
        // Pinned as a separate property because the Share menu code
        // reads `canShare` semantically; if a future state allows
        // streaming-share we'd diverge from `isReadable`.
        for state in BookFileState.allCases {
            let item = makeItem(fileState: state)
            #expect(item.canShare == item.isReadable)
        }
    }

    // MARK: - Default init still produces .local

    @Test func defaultInit_assumesLocal() {
        // Backward-compat for call sites that pre-date #47.
        let item = LibraryBookItem(
            fingerprintKey: "k",
            title: "T",
            author: nil,
            coverImagePath: nil,
            format: "epub",
            fileByteCount: 1,
            addedAt: Date(),
            lastOpenedAt: nil,
            isFavorite: false,
            totalReadingSeconds: 0,
            averagePagesPerHour: nil,
            averageWordsPerMinute: nil
        )
        #expect(item.fileState == .local)
        #expect(item.isReadable)
    }

}

@Suite("PersistenceActor+Library — fileState projection (#47 WI-5)")
struct PersistenceActorLibraryFileStateTests {

    @Test func fetchAllLibraryBooks_carriesFileState() async throws {
        let persistence = try CollectionTestHelper.makePersistence()

        let local = makeRecord(sha: String(repeating: "a", count: 64), fileState: .local, blobPath: nil)
        let remote = makeRecord(sha: String(repeating: "b", count: 64), fileState: .remoteOnly, blobPath: "p1")
        let failed = makeRecord(sha: String(repeating: "c", count: 64), fileState: .failed, blobPath: "p2")
        _ = try await persistence.insertBook(local)
        _ = try await persistence.insertBook(remote)
        _ = try await persistence.insertBook(failed)

        let items = try await persistence.fetchAllLibraryBooks()
        let byKey = Dictionary(uniqueKeysWithValues: items.map { ($0.fingerprintKey, $0) })

        #expect(byKey[local.fingerprintKey]?.fileState == .local)
        #expect(byKey[remote.fingerprintKey]?.fileState == .remoteOnly)
        #expect(byKey[failed.fingerprintKey]?.fileState == .failed)
    }

    private func makeRecord(sha: String, fileState: BookFileState, blobPath: String?) -> BookRecord {
        let fp = DocumentFingerprint(
            contentSHA256: sha,
            fileByteCount: 1024,
            format: .epub
        )
        return BookRecord(
            fingerprintKey: fp.canonicalKey,
            title: "T",
            author: nil,
            coverImagePath: nil,
            fingerprint: fp,
            provenance: ImportProvenance(
                source: .filesApp,
                importedAt: Date(timeIntervalSince1970: 1_700_000_000),
                originalURLBookmarkData: nil
            ),
            detectedEncoding: nil,
            addedAt: Date(),
            originalExtension: "epub",
            fileState: fileState,
            blobPath: blobPath
        )
    }
}

@Suite("PersistenceActor+Library — progressFraction projection (#60 WI-8)")
struct PersistenceActorLibraryProgressTests {

    /// A book with a saved reading position projects its
    /// `totalProgression` into `LibraryBookItem.progressFraction`; a
    /// book with no position projects `nil`. This is the end-to-end
    /// data path that drives the grid-card strip and the row ring.
    @Test func fetchAllLibraryBooks_projectsProgressFromReadingPosition() async throws {
        let persistence = try CollectionTestHelper.makePersistence()

        let read = makeRecord(sha: String(repeating: "a", count: 64))
        let unread = makeRecord(sha: String(repeating: "b", count: 64))
        _ = try await persistence.insertBook(read)
        _ = try await persistence.insertBook(unread)

        let locator = try #require(
            Locator.validated(bookFingerprint: read.fingerprint, totalProgression: 0.5)
        )
        try await persistence.savePosition(
            bookFingerprintKey: read.fingerprintKey,
            locator: locator,
            deviceId: "test-device"
        )

        let items = try await persistence.fetchAllLibraryBooks()
        let byKey = Dictionary(uniqueKeysWithValues: items.map { ($0.fingerprintKey, $0) })

        #expect(byKey[read.fingerprintKey]?.progressFraction == 0.5)
        #expect(byKey[read.fingerprintKey]?.readingProgressState == .inProgress(0.5))
        #expect(byKey[unread.fingerprintKey]?.progressFraction == nil)
        #expect(byKey[unread.fingerprintKey]?.readingProgressState == .notStarted)
    }

    /// A fully-read book (`totalProgression` 1.0) projects to the
    /// `.finished` state — drives the grid-card checkmark.
    @Test func fetchAllLibraryBooks_finishedBookProjectsFullProgress() async throws {
        let persistence = try CollectionTestHelper.makePersistence()
        let book = makeRecord(sha: String(repeating: "c", count: 64))
        _ = try await persistence.insertBook(book)

        let locator = try #require(
            Locator.validated(bookFingerprint: book.fingerprint, totalProgression: 1.0)
        )
        try await persistence.savePosition(
            bookFingerprintKey: book.fingerprintKey,
            locator: locator,
            deviceId: "test-device"
        )

        let items = try await persistence.fetchAllLibraryBooks()
        #expect(items.first?.progressFraction == 1.0)
        #expect(items.first?.readingProgressState == .finished)
    }

    private func makeRecord(sha: String) -> BookRecord {
        let fp = DocumentFingerprint(
            contentSHA256: sha,
            fileByteCount: 1024,
            format: .epub
        )
        return BookRecord(
            fingerprintKey: fp.canonicalKey,
            title: "T",
            author: nil,
            coverImagePath: nil,
            fingerprint: fp,
            provenance: ImportProvenance(
                source: .filesApp,
                importedAt: Date(timeIntervalSince1970: 1_700_000_000),
                originalURLBookmarkData: nil
            ),
            detectedEncoding: nil,
            addedAt: Date(),
            originalExtension: "epub",
            fileState: .local,
            blobPath: nil
        )
    }
}
