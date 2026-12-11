// Purpose: Task 0145 hardening of position sync: one flush per background, restore ids
// tied to the account, a byte cap on position pushes, and logs without server text.

import Foundation
import Testing
@testable import vreader

@Suite("Shpindex position sync hardening (task 0145)")
struct ShpindexPositionHardeningTests {

    @MainActor
    private func signedIn(syncs: @escaping @MainActor () -> Void = {}, defaults: UserDefaults? = nil,
                          candidates: @escaping ShpindexSyncCoordinator.RestoreCandidates = { nil }
    ) async -> (ShpindexSyncCoordinator, UserDefaults) {
        let defaults = defaults ?? UserDefaults(suiteName: "ShpindexPositionHardeningTests.\(UUID())")!
        let coordinator = ShpindexSyncCoordinator(
            defaults: defaults, tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in { syncs() } },
            restoreCandidates: candidates,
            delay: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        return (coordinator, defaults)
    }

    @Test("With a reader open, the app-level background flush stands down; the reader's forced flush syncs once")
    @MainActor
    func backgroundFlushRunsOnce() async {
        var syncs = 0
        let (coordinator, _) = await signedIn(syncs: { syncs += 1 })
        let before = syncs
        let reader = UUID()
        coordinator.registerBackgroundFlusher(reader)
        _ = coordinator.localPositionDidChange()

        #expect(coordinator.flushPendingPush(reason: ShpindexSyncCoordinator.appBackgroundReason, force: false) == nil)
        #expect(syncs == before)
        await coordinator.flushPendingPush(reason: ShpindexSyncCoordinator.appBackgroundReason, force: true)?.value
        #expect(syncs == before + 1)

        // Reader gone: the app-level flush works again.
        coordinator.unregisterBackgroundFlusher(reader)
        _ = coordinator.localPositionDidChange()
        await coordinator.flushPendingPush(reason: ShpindexSyncCoordinator.appBackgroundReason, force: false)?.value
        #expect(syncs == before + 2)
    }

    @Test("Sign-out clears restore ids, memory and persisted")
    @MainActor
    func signOutClearsRestoreIds() async {
        let (coordinator, defaults) = await signedIn(candidates: { ["book-a"] })
        #expect(coordinator.pendingRestoreBookIds == ["book-a"])
        #expect(defaults.stringArray(forKey: ShpindexSyncCoordinator.restorePendingIdsKey) == ["book-a"])
        await coordinator.signOut()
        #expect(coordinator.pendingRestoreBookIds.isEmpty)
        #expect(defaults.stringArray(forKey: ShpindexSyncCoordinator.restorePendingIdsKey) == nil)
    }

    private func op(_ n: Int, padding: Int) -> ShpindexPositionPushOp {
        let locator = #"{"href":"c.xhtml","locations":{"progression":0.5},"title":"\#(String(repeating: "x", count: padding))"}"#
        return ShpindexPositionPushOp(ShpindexPositionPushRecord(
            opId: UUID(), bookId: "book-\(n)", baseRev: 0, locatorData: Data(locator.utf8),
            fileSha256: nil, clientTime: Date()
        ))!
    }

    @Test("A position batch is cut to the byte cap and the body never exceeds it")
    func positionBatchIsBounded() throws {
        let ops = (0..<10).map { op($0, padding: 1_000) }
        let encoder = JSONEncoder()
        let cap = 3_500
        let (selected, body) = try ShpindexInkSyncClient.selectPositionBatch(
            from: ops, epoch: "ep", maxBytes: cap, encoder: encoder
        )
        #expect(selected.count >= 1 && selected.count < ops.count)
        #expect(body.count <= cap)
        #expect(selected.map(\.opId) == ops.prefix(selected.count).map(\.opId))
    }

    @Test("A single oversize op still goes out alone rather than wedging the queue")
    func oversizeOpGoesAlone() throws {
        let (selected, _) = try ShpindexInkSyncClient.selectPositionBatch(
            from: [op(1, padding: 5_000), op(2, padding: 10)], epoch: nil, maxBytes: 100, encoder: JSONEncoder()
        )
        #expect(selected.count == 1)
    }

    @Test("Error log summaries carry status or case only, never server text")
    func logSummaryOmitsServerText() {
        let secret = "SECRET-SERVER-DETAIL"
        let errors: [any Error] = [
            ShpindexSyncError.httpError(statusCode: 500, message: secret),
            ShpindexSyncError.decodingError(secret),
            ShpindexSyncError.invalidURL(secret)
        ]
        for error in errors { #expect(!error.shpindexLogSummary.contains(secret)) }
        #expect(ShpindexSyncError.httpError(statusCode: 500, message: secret).shpindexLogSummary == "httpError(500)")
    }
}
