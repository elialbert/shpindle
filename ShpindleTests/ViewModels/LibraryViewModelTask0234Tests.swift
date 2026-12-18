// Purpose: Task 0234 — "Remove download" says why it refused, and a closed book's progress
// reaches the library list without a full reload.

import Foundation
import Testing
@testable import Shpindle

@Suite("LibraryViewModel — task 0234")
@MainActor
struct LibraryViewModelTask0234Tests {
    @Test(arguments: [
        (RemoveDownloadOutcome.unsyncedChanges, "haven't synced"),
        (RemoveDownloadOutcome.bookOpen, "Close the book"),
        (RemoveDownloadOutcome.failed, "Try again in a moment"),
    ])
    func removeDownloadRefusalNamesTheReason(outcome: RemoveDownloadOutcome, expected: String) async {
        let vm = LibraryViewModel(persistence: MockLibraryPersistence())
        vm.removeDownloadHandler = { _ in outcome }

        await vm.removeDownload(fingerprintKey: "epub:abc123:1024")

        #expect(vm.errorMessage?.contains(expected) == true)
    }

    @Test func removeDownloadSuccessShowsNoError() async {
        let vm = LibraryViewModel(persistence: MockLibraryPersistence())
        vm.removeDownloadHandler = { _ in .removed }

        await vm.removeDownload(fingerprintKey: "epub:abc123:1024")

        #expect(vm.errorMessage == nil)
    }

    @Test func refreshProgressPatchesOnlyThatBooksProgress() async {
        let mock = MockLibraryPersistence()
        let readAt = Date(timeIntervalSince1970: 1_000)
        await mock.seed(.stub(fingerprintKey: "epub:a:1", lastReadAt: readAt, progressFraction: 0.2))
        await mock.seed(.stub(fingerprintKey: "epub:b:1", progressFraction: 0.5))
        let vm = LibraryViewModel(persistence: mock)
        await vm.loadBooks()

        await mock.seed(.stub(fingerprintKey: "epub:a:1", lastReadAt: nil, progressFraction: 0.6))
        await mock.seed(.stub(fingerprintKey: "epub:b:1", progressFraction: 0.9))
        await vm.refreshProgress(fingerprintKey: "epub:a:1")

        let a = vm.books.first { $0.fingerprintKey == "epub:a:1" }
        let b = vm.books.first { $0.fingerprintKey == "epub:b:1" }
        #expect(a?.progressFraction == 0.6)
        #expect(a?.lastReadAt == readAt)
        #expect(b?.progressFraction == 0.5)
    }

    @Test func refreshProgressForAVanishedBookChangesNothing() async {
        let mock = MockLibraryPersistence()
        await mock.seed(.stub(fingerprintKey: "epub:a:1", progressFraction: 0.2))
        let vm = LibraryViewModel(persistence: mock)
        await vm.loadBooks()

        await mock.reset()
        await vm.refreshProgress(fingerprintKey: "epub:a:1")

        #expect(vm.books.first?.progressFraction == 0.2)
    }
}
