// Purpose: New-device restore of recent unfinished books (task 92). Selection keeps
// books read within the window and not finished, skips old, finished, fileless or
// removed books, and the coordinator evaluates restore exactly once per device.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Answers the own-feed pull with one fixed page and accepts any push.
private actor PagedTransport: ShpindexHTTPTransport {
    private let page: String
    init(page: String) { self.page = page }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/sync/changes":
            return ShpindexHTTPResponse(statusCode: 200, body: Data(page.utf8))
        case "/v1/team/changes":
            return ShpindexHTTPResponse(statusCode: 200, body: Data(#"{"changes":[],"cursor":"t:1","has_more":false,"head_rev":0}"#.utf8))
        case "/v1/sync/push":
            return ShpindexHTTPResponse(statusCode: 200, body: Data(#"{"results":[],"head_rev":9}"#.utf8))
        default:
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted \(request.url.path)")
        }
    }
}

@Suite("Shpindex new-device restore (task 92)")
struct ShpindexPositionRestoreTests {

    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    private func candidate(
        _ id: String, daysAgo: Double?, total: Double? = 0.4, deleted: Bool = false,
        hasFile: Bool = true, removed: Bool = false
    ) -> ShpindexPositionRestore.Candidate {
        ShpindexPositionRestore.Candidate(
            bookId: id,
            positionTime: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
            totalProgression: total,
            positionDeleted: deleted,
            hasFile: hasFile,
            bookRemoved: removed
        )
    }

    @Test("Selection keeps recent unfinished books, newest first, and skips the rest")
    func selectionRules() {
        let chosen = ShpindexPositionRestore.select([
            candidate("older-recent", daysAgo: 30),
            candidate("newest", daysAgo: 1, total: nil),
            candidate("too-old", daysAgo: Double(ShpindexPositionRestore.windowDays) + 1),
            candidate("finished", daysAgo: 2, total: ShpindexPositionRestore.finishedProgression),
            candidate("no-file", daysAgo: 2, hasFile: false),
            candidate("removed", daysAgo: 2, removed: true),
            candidate("cleared", daysAgo: 2, deleted: true),
            candidate("no-time", daysAgo: nil),
            candidate("almost-done", daysAgo: 3, total: 0.97)
        ], now: now)
        #expect(chosen == ["newest", "almost-done", "older-recent"])
        #expect(ShpindexPositionRestore.windowDays == 60)
    }

    @Test("Selection is capped")
    func selectionIsCapped() {
        let many = (0..<50).map { candidate("b\($0)", daysAgo: Double($0) / 10) }
        #expect(ShpindexPositionRestore.select(many, now: now).count == ShpindexPositionRestore.maxBooks)
    }

    private static let sha = String(repeating: "c", count: 64)

    private func bookRow(_ id: String, file: Bool) -> String {
        let fileJSON = file ? #","file":{"sha256":"\#(Self.sha)","fingerprint":"epub:\#(Self.sha):2048"}"# : ""
        return #"{"type":"book","id":"\#(id)","rev":2,"deleted":false,"data":{"removed":false\#(fileJSON)}}"#
    }

    private func positionRow(_ id: String, rev: Int, total: Double, time: String) -> String {
        """
        {"type":"position","id":"\(id)","rev":\(rev),"deleted":false,
         "data":{"book_id":"\(id)","locator":{"href":"c.xhtml","type":"application/xhtml+xml",
         "locations":{"progression":0.1,"totalProgression":\(total)}},"file_sha256":"\(Self.sha)",
         "device_id":"other","device_name":"iPad","client_time":"\(time)","updated_at":"\(time)"}}
        """
    }

    @Test("A fresh device picks only recent unfinished books with a file; a local library blocks restore")
    func storeSelectionFromPulledRows() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        let recent = "00000000-0000-4000-8000-000000000001"
        let old = "00000000-0000-4000-8000-000000000002"
        let finished = "00000000-0000-4000-8000-000000000003"
        let noFile = "00000000-0000-4000-8000-000000000004"
        let rows = [
            bookRow(recent, file: true), bookRow(old, file: true),
            bookRow(finished, file: true), bookRow(noFile, file: false),
            positionRow(recent, rev: 5, total: 0.3, time: "2026-12-01T10:00:00Z"),
            positionRow(old, rev: 6, total: 0.3, time: "2026-09-01T10:00:00Z"),
            positionRow(finished, rev: 7, total: 0.99, time: "2026-12-02T10:00:00Z"),
            positionRow(noFile, rev: 8, total: 0.3, time: "2026-12-03T10:00:00Z")
        ]
        let page = #"{"changes":[\#(rows.joined(separator: ","))],"cursor":"i:ep1:tenantA:8","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":8}"#
        let client = ShpindexInkSyncClient(
            baseURL: URL(string: "https://sync.example.test")!, bearerToken: "tok",
            transport: PagedTransport(page: page), store: persistence
        )
        _ = try await client.syncAll()

        #expect(try await persistence.positionRestoreBookIds(now: now) == [recent])

        _ = try await PersistenceTestHelper.insertBook(persistence: persistence)
        #expect(try await persistence.positionRestoreBookIds(now: now) == nil)
    }

    @Test("Restore is evaluated once, even when the books are later deleted")
    @MainActor
    func restoreRunsOnce() async {
        let defaults = UserDefaults(suiteName: "ShpindexPositionRestoreTests.\(UUID())")!
        var calls = 0
        let coordinator = ShpindexSyncCoordinator(
            defaults: defaults, tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in {} },
            restoreCandidates: {
                calls += 1
                return ["book-a", "book-b"]
            }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        #expect(calls == 1)
        #expect(coordinator.takeRestoreBookIds() == ["book-a", "book-b"])
        #expect(coordinator.takeRestoreBookIds().isEmpty)
        coordinator.restoreDidQueue()
        #expect(defaults.bool(forKey: ShpindexSyncCoordinator.restoreEvaluatedKey))

        await coordinator.requestSync()?.value
        #expect(calls == 1)
        #expect(coordinator.pendingRestoreBookIds.isEmpty)
    }

    @Test("Restore ids taken but never queued (app killed, library not ready) come back next sync")
    @MainActor
    func unqueuedRestoreIsHandedOutAgain() async {
        let suite = "ShpindexPositionRestoreTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let tokens = MemoryTokens()  // the keychain survives a relaunch
        var calls = 0
        let candidates: ShpindexSyncCoordinator.RestoreCandidates = {
            calls += 1
            return ["book-a"]
        }
        let first = ShpindexSyncCoordinator(
            defaults: defaults, tokens: tokens, transport: AccountTransport(),
            makeSync: { _, _ in {} }, restoreCandidates: candidates
        )
        await first.signIn(server: "https://example.test", username: "reader", password: "password")
        await first.requestSync()?.value
        #expect(first.takeRestoreBookIds() == ["book-a"])
        #expect(!defaults.bool(forKey: ShpindexSyncCoordinator.restoreEvaluatedKey))

        // Same process: the next sync hands the ids out again.
        await first.requestSync()?.value
        #expect(first.pendingRestoreBookIds == ["book-a"])

        // Relaunch (new coordinator, same defaults and keychain, already signed in):
        // still pending, no re-selection.
        let second = ShpindexSyncCoordinator(
            defaults: defaults, tokens: tokens, transport: AccountTransport(),
            makeSync: { _, _ in {} }, restoreCandidates: candidates
        )
        await second.requestSync()?.value
        #expect(calls == 1)
        #expect(second.takeRestoreBookIds() == ["book-a"])
        second.restoreDidQueue()
        await second.requestSync()?.value
        #expect(second.pendingRestoreBookIds.isEmpty)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("A non-empty local library marks restore evaluated without queuing anything")
    @MainActor
    func nonEmptyLibrarySkipsRestore() async {
        let defaults = UserDefaults(suiteName: "ShpindexPositionRestoreTests.\(UUID())")!
        let coordinator = ShpindexSyncCoordinator(
            defaults: defaults, tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in {} }, restoreCandidates: { nil }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        #expect(coordinator.pendingRestoreBookIds.isEmpty)
        #expect(defaults.bool(forKey: ShpindexSyncCoordinator.restoreEvaluatedKey))
    }

    @Test("Turning the setting off skips restore")
    @MainActor
    func settingOffSkipsRestore() async {
        let defaults = UserDefaults(suiteName: "ShpindexPositionRestoreTests.\(UUID())")!
        defaults.set(false, forKey: ShpindexSyncCoordinator.restoreEnabledKey)
        var calls = 0
        let coordinator = ShpindexSyncCoordinator(
            defaults: defaults, tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in {} }, restoreCandidates: { calls += 1; return ["x"] }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        #expect(calls == 0)
        #expect(coordinator.pendingRestoreBookIds.isEmpty)
    }

    @Test("A saved position syncs after the 5 s debounce")
    @MainActor
    func positionChangeIsDebounced() async {
        var waits: [Duration] = []
        var syncs = 0
        let coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexPositionRestoreTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in { syncs += 1 } },
            delay: { duration in await MainActor.run { waits.append(duration) } }
        )
        #expect(coordinator.localPositionDidChange() == nil)
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        let before = syncs
        await coordinator.localPositionDidChange()?.value
        #expect(waits.contains(ShpindexSyncCoordinator.positionPushDebounce))
        #expect(syncs == before + 1)
    }

    @Test("Leaving the book or backgrounding pushes now instead of waiting out the debounce")
    @MainActor
    func flushSkipsTheDebounce() async {
        var syncs = 0
        let coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexPositionRestoreTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in { syncs += 1 } },
            // A debounce that never ends on its own: only a flush can push.
            delay: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        let before = syncs

        // Nothing pending and not forced: no sync.
        #expect(coordinator.flushPendingPush(reason: "test", force: false) == nil)

        let debounce = coordinator.localPositionDidChange()
        await coordinator.flushPendingPush(reason: "test", force: false)?.value
        #expect(syncs == before + 1)
        await debounce?.value  // cancelled by the flush, so it returns without syncing
        #expect(syncs == before + 1)

        // The reader forces a flush after its final save even with no debounce seen yet.
        await coordinator.flushPendingPush(reason: "book closed", force: true)?.value
        #expect(syncs == before + 2)
    }
}
