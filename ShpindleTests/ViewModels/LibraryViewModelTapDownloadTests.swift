// Purpose: Tapping a not-downloaded book downloads it, then opens it (task 0128).

import Testing
import Foundation
@testable import Shpindle

@Suite("LibraryViewModel tap to download")
@MainActor
struct LibraryViewModelTapDownloadTests {
    private static let key = "epub:abc123:1024"

    @MainActor private final class Harness {
        let mock = MockLibraryPersistence()
        let vm: LibraryViewModel
        var downloads: [String] = []
        var opened: [LibraryBookItem] = []
        var outcome = BookDownloadOutcome.downloaded
        var gate: CheckedContinuation<Void, Never>?
        var holdDownload = false

        init() { vm = LibraryViewModel(persistence: mock) }

        func wire() {
            vm.downloadBookHandler = { [self] key in
                downloads.append(key)
                if holdDownload { await withCheckedContinuation { gate = $0 } }
                if outcome == .downloaded { await mock.seed(.stub(fingerprintKey: key)) }
                return outcome
            }
        }

        func tap(_ book: LibraryBookItem) async { await vm.tapBook(book) { self.opened.append($0) } }
    }

    private func make(_ extra: [LibraryBookItem] = []) async -> (Harness, LibraryBookItem) {
        let h = Harness()
        let remote = LibraryBookItem.stub(fingerprintKey: Self.key, fileState: .remoteOnly)
        await h.mock.seedMany([remote] + extra)
        await h.vm.loadBooks()
        h.wire()
        return (h, remote)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { await Task.yield() }
    }

    @Test func tapDownloadsThenOpensTheBook() async {
        let (h, remote) = await make()
        await h.tap(remote)
        #expect(h.downloads == [Self.key])
        #expect(h.opened.map(\.fingerprintKey) == [Self.key])
        #expect(h.opened.first?.isReadable == true)
        #expect(h.vm.downloadingKeys.isEmpty)
        #expect(h.vm.errorMessage == nil)
    }

    @Test func readableBookOpensWithoutDownloading() async {
        let local = LibraryBookItem.stub(fingerprintKey: "epub:local:1")
        let (h, _) = await make([local])
        await h.tap(local)
        #expect(h.downloads.isEmpty)
        #expect(h.opened == [local])
    }

    @Test func secondTapWhileDownloadingStartsNoSecondDownload() async {
        let (h, remote) = await make()
        h.holdDownload = true
        let first = Task { await h.tap(remote) }
        await waitUntil { h.gate != nil }
        #expect(h.vm.downloadingKeys == [Self.key])
        await h.tap(remote)
        #expect(h.downloads.count == 1)
        h.gate?.resume()
        await first.value
        #expect(h.downloads.count == 1)
        #expect(h.opened.count == 1)
    }

    @Test func repeatTapOnABookThatLooksReadableMidDownloadWaitsForTheDownload() async {
        let (h, remote) = await make()
        h.holdDownload = true
        let first = Task { await h.tap(remote) }
        await waitUntil { h.gate != nil }
        // The importer has set .local and posted .bookDidImport; verify/link are still running.
        let imported = LibraryBookItem.stub(fingerprintKey: Self.key)
        await h.mock.seed(imported)
        await h.vm.loadBooks()
        await h.tap(imported)
        #expect(h.opened.isEmpty)
        #expect(h.downloads.count == 1)
        h.gate?.resume()
        await first.value
        #expect(h.opened.count == 1)
    }

    @Test func failureKeepsTheBookRemoteOnlyAndShowsFriendlyMessage() async {
        let (h, remote) = await make()
        h.outcome = .failed
        await h.tap(remote)
        #expect(h.opened.isEmpty)
        #expect(h.vm.transientMessage == "Couldn't download — check your connection")
        #expect(h.vm.errorMessage == nil)
        #expect(h.vm.books.first { $0.fingerprintKey == Self.key }?.fileState == .remoteOnly)
        #expect(h.vm.downloadingKeys.isEmpty)
    }

    @Test func unlinkedBookGetsAClearMessageThatDoesNotBlameTheUser() async {
        let (h, remote) = await make()
        h.outcome = .notLinked
        await h.tap(remote)
        #expect(h.opened.isEmpty)
        let message = h.vm.transientMessage ?? ""
        #expect(!message.isEmpty)
        #expect(!message.localizedCaseInsensitiveContains("import"))
        #expect(!message.localizedCaseInsensitiveContains("add it"))
        #expect(h.vm.errorMessage == nil)
    }

    @Test func tappingAnotherBookMeanwhileFinishesTheDownloadButDoesNotOpen() async {
        let local = LibraryBookItem.stub(fingerprintKey: "epub:local:1")
        let (h, remote) = await make([local])
        h.holdDownload = true
        let first = Task { await h.tap(remote) }
        await waitUntil { h.gate != nil }
        await h.tap(local)
        h.gate?.resume()
        await first.value
        #expect(h.opened == [local])
        let row = h.vm.books.first { $0.fingerprintKey == Self.key }
        #expect(row?.fileState == .local)
    }

    @Test func leavingTheLibraryMeanwhileDoesNotOpen() async {
        let (h, remote) = await make()
        h.holdDownload = true
        let first = Task { await h.tap(remote) }
        await waitUntil { h.gate != nil }
        h.vm.cancelPendingOpen()
        h.gate?.resume()
        await first.value
        #expect(h.opened.isEmpty)
        #expect(h.vm.books.first { $0.fingerprintKey == Self.key }?.fileState == .local)
    }

    @Test func noServerWiredGivesAMessageNotAnAlert() async {
        let (h, remote) = await make()
        h.vm.downloadBookHandler = nil
        await h.tap(remote)
        #expect(h.vm.transientMessage != nil)
        #expect(h.vm.errorMessage == nil)
        #expect(h.opened.isEmpty)
    }
}

@Suite("ShpindexTransferGate")
@MainActor
struct ShpindexTransferGateTests {
    @Test func secondCallerWaitsForTheFirst() async {
        let gate = ShpindexTransferGate()
        var events: [String] = []
        await gate.acquire("book")
        let second = Task { @MainActor in
            await gate.acquire("book")
            events.append("second")
            gate.release("book")
        }
        #expect(gate.isBusy("book"))
        for _ in 0..<50 { await Task.yield() }
        #expect(events.isEmpty)
        gate.release("book")
        await second.value
        #expect(events == ["second"])
        #expect(!gate.isBusy("book"))
        // Different books never wait on each other.
        await gate.acquire("other")
        gate.release("other")
    }
}
