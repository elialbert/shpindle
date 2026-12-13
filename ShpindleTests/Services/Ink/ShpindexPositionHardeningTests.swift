// Purpose: Task 0145 hardening of position sync: one flush per background, restore ids
// tied to the account, a byte cap on position pushes, and logs without server text.

import Foundation
import os
import SwiftData
import Testing
@testable import Shpindle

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

    @Test("A reader released without unregistering stops holding the app-level flush back")
    @MainActor
    func releasedReaderLapses() async {
        let (coordinator, _) = await signedIn()
        var owner: NSObject? = NSObject()
        coordinator.registerBackgroundFlusher(UUID(), owner: owner)
        #expect(coordinator.backgroundFlushers == 1)
        owner = nil
        #expect(coordinator.backgroundFlushers == 0)
    }

    @Test("Closing a reader removes its flush registration; unregistering twice is harmless")
    @MainActor
    func closeUnregisters() async {
        let (coordinator, _) = await signedIn()
        let reader = UUID()
        coordinator.registerBackgroundFlusher(reader)
        #expect(coordinator.backgroundFlushers == 1)
        coordinator.unregisterBackgroundFlusher(reader)
        coordinator.unregisterBackgroundFlusher(reader)
        #expect(coordinator.backgroundFlushers == 0)
    }

    @Test("600 sent ops that keep failing do not hold back a fresh one")
    func claimDoesNotStarve() async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV16.models),
            configurations: [ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)]
        )
        let context = ModelContext(container)
        let locator = Data(#"{"href":"c.xhtml","locations":{"progression":0.5}}"#.utf8)
        for n in 0..<600 {
            let state = ShpindexPositionState(bookId: "old-\(n)")
            state.pendingOpId = UUID()
            state.pendingLocatorData = locator
            state.pendingSent = true
            state.pendingClientTime = Date(timeIntervalSince1970: 1_000 + Double(n))
            context.insert(state)
        }
        let fresh = ShpindexPositionState(bookId: "zz-fresh")
        fresh.pendingOpId = UUID()
        fresh.pendingLocatorData = locator
        fresh.pendingClientTime = Date(timeIntervalSince1970: 5_000)
        context.insert(fresh)
        try context.save()

        let persistence = PersistenceActor(modelContainer: container)
        let first = try await persistence.claimPositionOpsForPush()
        #expect(first.count == 500)
        #expect(first.contains { $0.bookId == "zz-fresh" })
        // Every push fails, so every op stays sent. Retries rotate: within a few
        // claims every op, the fresh one included, is tried again, and the fresh op
        // is never stuck behind the 600 older ones.
        await persistence.markPositionOpsAttempted(opIds: first.map(\.opId))
        var seen = Set(first.map(\.bookId))
        var freshRetried = false
        for _ in 0..<3 {
            let claim = try await persistence.claimPositionOpsForPush()
            #expect(claim.count == 500)
            await persistence.markPositionOpsAttempted(opIds: claim.map(\.opId))
            freshRetried = freshRetried || claim.contains { $0.bookId == "zz-fresh" }
            seen.formUnion(claim.map(\.bookId))
        }
        #expect(freshRetried)
        #expect(seen.count == 601)
    }

    @Test("Byte-capped pushes that all fail still retry a fresh op: 600 old retries, ~100 fit a request")
    func byteCapAndTransportFailureDoNotStarveFreshOp() async throws {
        let container = try PersistenceTestHelper.makeContainer()
        let persistence = PersistenceActor(modelContainer: container)
        let context = ModelContext(container)
        let locator = Data(#"{"href":"c.xhtml","locations":{"progression":0.5}}"#.utf8)
        for n in 0..<600 {
            let state = ShpindexPositionState(bookId: "old-\(n)")
            state.pendingOpId = UUID()
            state.pendingLocatorData = locator
            state.pendingSent = true
            state.pendingClientTime = Date(timeIntervalSince1970: 1_000 + Double(n))
            context.insert(state)
        }
        let fresh = ShpindexPositionState(bookId: "zz-fresh")
        fresh.pendingOpId = UUID()
        fresh.pendingLocatorData = locator
        fresh.pendingClientTime = Date(timeIntervalSince1970: 5_000)
        context.insert(fresh)
        try context.save()

        let transport = FailingPushTransport()
        let client = ShpindexInkSyncClient(
            baseURL: URL(string: "https://example.test")!, bearerToken: "tok", transport: transport,
            store: persistence, maxPushRequestBytes: 20_000
        )
        for _ in 0..<12 {
            _ = try? await client.pushPositions()
        }
        let attempts = transport.attempts
        #expect(attempts.count == 12)
        // Each request carries well under the 500 claimed ops (the byte cap cut it).
        #expect(attempts.allSatisfy { $0.components(separatedBy: "old-").count - 1 < 300 })
        #expect(attempts.filter { $0.contains("zz-fresh") }.count >= 2, "the fresh op is retried")
        let all = Set((0..<600).map { "old-\($0)\"" }.filter { id in attempts.contains { $0.contains(id) } })
        #expect(all.count == 600, "every old op also gets a turn")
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
        let cap = 3_500
        let batch = try ShpindexInkSyncClient.selectPositionBatch(
            from: ops, epoch: "ep", maxBytes: cap, encoder: JSONEncoder()
        )
        #expect(batch.selected.count >= 1 && batch.selected.count < ops.count)
        #expect(batch.body.count <= cap)
        #expect(batch.oversized.isEmpty)
        #expect(batch.selected.map(\.opId) == ops.prefix(batch.selected.count).map(\.opId))
    }

    @Test("An op that cannot fit the cap even alone is set aside, never selected for sending")
    func oversizeOpIsNotSent() throws {
        let big = op(1, padding: 5_000)
        let small = op(2, padding: 10)
        let probe = try ShpindexInkSyncClient.selectPositionBatch(
            from: [small], epoch: nil, maxBytes: 1_000_000, encoder: JSONEncoder()
        )
        let cap = probe.body.count + 20
        let batch = try ShpindexInkSyncClient.selectPositionBatch(
            from: [big, small], epoch: nil, maxBytes: cap, encoder: JSONEncoder()
        )
        #expect(batch.oversized.map(\.opId) == [big.opId])
        #expect(batch.selected.map(\.opId) == [small.opId])
        #expect(batch.body.count <= cap)
        #expect(!batch.envelopeTooLarge)
    }

    @Test("An envelope that exceeds the cap on its own selects nothing")
    func oversizeEnvelopeSelectsNothing() throws {
        let batch = try ShpindexInkSyncClient.selectPositionBatch(
            from: [op(1, padding: 10)], epoch: String(repeating: "e", count: 500), maxBytes: 100, encoder: JSONEncoder()
        )
        #expect(batch.envelopeTooLarge)
        #expect(batch.selected.isEmpty)
    }

    // MARK: Restore partial failure

    @Test("Partial restore lookup failure keeps only the failed ids and re-offers them next sync")
    @MainActor
    func restorePartialFailureRetries() async {
        var offered = ["a", "b"]
        let (coordinator, defaults) = await signedIn(candidates: { offered })
        #expect(coordinator.pendingRestoreBookIds == ["a", "b"])
        offered = ["zzz-not-used"]
        coordinator.restoreDidQueue(retrying: ["b"])
        #expect(defaults.stringArray(forKey: ShpindexSyncCoordinator.restorePendingIdsKey) == ["b"])
        #expect(!defaults.bool(forKey: ShpindexSyncCoordinator.restoreEvaluatedKey))

        #expect(coordinator.takeRestoreBookIds() == ["a", "b"])
        await coordinator.requestSync()?.value
        #expect(coordinator.pendingRestoreBookIds == ["b"])

        coordinator.restoreDidQueue()
        #expect(defaults.stringArray(forKey: ShpindexSyncCoordinator.restorePendingIdsKey) == nil)
        #expect(defaults.bool(forKey: ShpindexSyncCoordinator.restoreEvaluatedKey))
    }

    // MARK: Flusher registration

    @Test("With no reader registered (not yet able to flush) the app-level background flush still runs")
    @MainActor
    func unregisteredReaderDoesNotSuppressAppFlush() async {
        var syncs = 0
        let (coordinator, _) = await signedIn(syncs: { syncs += 1 })
        let before = syncs
        _ = coordinator.localPositionDidChange()
        await coordinator.flushPendingPush(reason: ShpindexSyncCoordinator.appBackgroundReason, force: false)?.value
        #expect(syncs == before + 1)
    }

    // MARK: Client push rounds

    private actor Counter {
        private var ids: [String: Int] = [:]
        private(set) var requestCount = 0
        private(set) var bodySizes: [Int] = []
        func record(_ opIds: [String], bodySize: Int) {
            requestCount += 1
            bodySizes.append(bodySize)
            for id in opIds { ids[id, default: 0] += 1 }
        }
        var maxSendsPerOp: Int { ids.values.max() ?? 0 }
        var sentIds: Set<String> { Set(ids.keys) }
    }

    private actor PushTransport: ShpindexHTTPTransport {
        let counter: Counter
        let retryIndexes: Set<Int>
        init(counter: Counter, retryIndexes: Set<Int>) { self.counter = counter; self.retryIndexes = retryIndexes }
        func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
            switch request.url.path {
            case "/v1/sync/changes":
                let body = #"{"changes":[],"cursor":"i:ep1:t:5","epoch":"ep1","tenant_id":"t","has_more":false,"head_rev":5}"#
                return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
            case "/v1/sync/push":
                let ops = (try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])?["ops"]
                    as? [[String: Any]] ?? []
                await counter.record(ops.compactMap { $0["op_id"] as? String }, bodySize: request.body?.count ?? 0)
                let results = ops.enumerated().map { index, op -> [String: Any] in
                    var r: [String: Any] = ["op_id": op["op_id"] ?? "", "rev": 42,
                                            "status": retryIndexes.contains(index) ? "retry" : "applied"]
                    if let bookId = op["book_id"] { r["book_id"] = bookId; r["id"] = bookId }
                    return r
                }
                let body = try JSONSerialization.data(withJSONObject: ["results": results, "head_rev": 42])
                return ShpindexHTTPResponse(statusCode: 200, body: body)
            default:
                throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted")
            }
        }
    }

    @Test("An anchor upgrade is pushed once; an echo, a repeat and an unanchored save queue nothing (0210)")
    func anchorUpgradePushedOnceNeverDowngraded() async throws {
        let persistence = try await linkedBooks(1)
        let fp = DocumentFingerprint(contentSHA256: String(format: "%064x", 1), fileByteCount: 2048, format: .epub)
        func save(anchored: Bool) async throws {
            let legacy = Shpindle.Locator(
                bookFingerprint: fp, href: "ch5.xhtml", progression: 0.55, totalProgression: 0.37, cfi: nil,
                page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            )
            let anchor = anchored
                ? #","shpindleAnchor":{"v":1,"offset":42,"length":9000,"prefix":"the end of a ","suffix":"sentence here"}"#
                : ""
            let envelope = ShpindleLocator(
                fingerprintKey: fp.canonicalKey, originalFormat: .epub, engine: .readium,
                readiumLocatorJSON: #"{"href":"/ch5.xhtml","type":"application/xhtml+xml","locations":{"progression":0.55,"position":9\#(anchor)}}"#,
                legacyLocator: legacy
            )
            try await persistence.saveShpindleLocator(
                bookFingerprintKey: fp.canonicalKey, shpindleLocator: envelope, legacyLocator: legacy, deviceId: "d"
            )
        }
        // Settle the unanchored first push as the server's position.
        let first = try await persistence.claimPositionOpsForPush()
        #expect(first.count == 1)
        try await persistence.applyPositionPushApplied(opId: first[0].opId, bookId: first[0].bookId, rev: 4)

        try await save(anchored: true)  // upgrade
        let upgrade = try await persistence.claimPositionOpsForPush()
        #expect(upgrade.count == 1)
        #expect(ShpindexPositionLocator.contentAnchor(of: upgrade.first?.locatorData) != nil)
        try await persistence.applyPositionPushApplied(opId: upgrade[0].opId, bookId: upgrade[0].bookId, rev: 5)

        try await save(anchored: true)   // echo: no loop
        try await save(anchored: false)  // other layout, same place: never strips the anchor
        #expect(try await persistence.claimPositionOpsForPush().isEmpty)
    }

    @Test("An anchored op in flight is not followed by an unanchored one for the same place (0210)")
    func unanchoredNeverFollowsAnchoredInFlight() async throws {
        let persistence = try await linkedBooks(1)
        let fp = DocumentFingerprint(contentSHA256: String(format: "%064x", 1), fileByteCount: 2048, format: .epub)
        func save(anchored: Bool) async throws {
            let legacy = Shpindle.Locator(
                bookFingerprint: fp, href: "ch5.xhtml", progression: 0.7, totalProgression: 0.4, cfi: nil,
                page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            )
            let anchor = anchored
                ? #","shpindleAnchor":{"v":1,"offset":42,"length":9000,"prefix":"the end of a ","suffix":"sentence here"}"#
                : ""
            let envelope = ShpindleLocator(
                fingerprintKey: fp.canonicalKey, originalFormat: .epub, engine: .readium,
                readiumLocatorJSON: #"{"href":"/ch5.xhtml","type":"application/xhtml+xml","locations":{"progression":0.7,"position":11\#(anchor)}}"#,
                legacyLocator: legacy
            )
            try await persistence.saveShpindleLocator(
                bookFingerprintKey: fp.canonicalKey, shpindleLocator: envelope, legacyLocator: legacy, deviceId: "d"
            )
        }
        try await save(anchored: true)
        let sent = try await persistence.claimPositionOpsForPush()  // marks the op sent
        #expect(sent.count == 1)
        try await save(anchored: false)  // same place, no anchor
        #expect(try await persistence.claimPositionOpsForPush().filter { $0.opId != sent[0].opId }.isEmpty)
        #expect(ShpindexPositionLocator.contentAnchor(of: sent[0].locatorData) != nil)
    }

    private func linkedBooks(_ count: Int) async throws -> PersistenceActor {
        let persistence = try PersistenceTestHelper.makePersistence()
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        for n in 0..<count {
            let sha = String(format: "%064x", n + 1)
            let fp = DocumentFingerprint(contentSHA256: sha, fileByteCount: 2048, format: .epub)
            _ = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha, byteCount: 2048)
            let json = """
            {"id":"\(UUID().uuidString.lowercased())","rev":3,"title":"B\(n)","authors":[],
             "file":{"sha256":"\(sha)","size":2048,"fingerprint":"\(fp.canonicalKey)"}}
            """
            let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
            try await persistence.linkShpindexLibraryBook(book, fingerprint: fp, accountKey: "acct")
            let legacy = Shpindle.Locator(
                bookFingerprint: fp, href: "ch5.xhtml", progression: 0.55, totalProgression: 0.37, cfi: nil,
                page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            )
            let envelope = ShpindleLocator(
                fingerprintKey: fp.canonicalKey, originalFormat: .epub, engine: .readium,
                readiumLocatorJSON: #"{"href":"/ch5.xhtml","type":"application/xhtml+xml","locations":{"progression":0.55,"position":9}}"#,
                legacyLocator: legacy
            )
            try await persistence.saveShpindleLocator(
                bookFingerprintKey: fp.canonicalKey, shpindleLocator: envelope, legacyLocator: legacy, deviceId: "d"
            )
        }
        return persistence
    }

    private func client(_ persistence: PersistenceActor, retry: Set<Int>, maxBytes: Int? = nil)
        -> (ShpindexInkSyncClient, Counter) {
        let counter = Counter()
        let transport = PushTransport(counter: counter, retryIndexes: retry)
        let c = ShpindexInkSyncClient(
            baseURL: URL(string: "https://sync.example.test")!, bearerToken: "tok", transport: transport,
            store: persistence, maxPushRequestBytes: maxBytes ?? ShpindexInkSyncClient.defaultMaxPushRequestBytes
        )
        return (c, counter)
    }

    @Test("All-retry batch: each op is sent once per pass and the pass terminates")
    func allRetryTerminates() async throws {
        let persistence = try await linkedBooks(3)
        let (c, counter) = client(persistence, retry: [0, 1, 2])
        _ = try await c.pushPositions()
        #expect(await counter.requestCount >= 1)
        #expect(await counter.requestCount <= ShpindexInkSyncClient.maxPositionPushRounds)
        #expect(await counter.maxSendsPerOp == 1)
    }

    @Test("Mixed batch: retry ops are not re-sent while applied ops are settled")
    func mixedBatchDoesNotResendRetry() async throws {
        let persistence = try await linkedBooks(3)
        let (c, counter) = client(persistence, retry: [1])
        _ = try await c.pushPositions()
        #expect(await counter.maxSendsPerOp == 1)
        #expect(await counter.requestCount <= ShpindexInkSyncClient.maxPositionPushRounds)
        // Applied ops are gone; a second pass only carries the retry op.
        let (c2, counter2) = client(persistence, retry: [])
        _ = try await c2.pushPositions()
        #expect(await counter2.requestCount == 1)
    }

    @Test("A restore lookup finishing after an account change does not write ids back")
    @MainActor
    func lateRestoreResultIsDiscarded() async {
        let (coordinator, defaults) = await signedIn(candidates: { ["a", "b"] })
        let session = coordinator.librarySession
        await coordinator.signOut()
        #expect(defaults.stringArray(forKey: ShpindexSyncCoordinator.restorePendingIdsKey) == nil)
        coordinator.restoreDidQueue(retrying: ["a"], session: session)
        #expect(defaults.stringArray(forKey: ShpindexSyncCoordinator.restorePendingIdsKey) == nil)
        coordinator.restoreDidQueue(session: session)
        #expect(!defaults.bool(forKey: ShpindexSyncCoordinator.restoreEvaluatedKey))
    }

    @Test("A tight byte cap forces several requests, each op sent once")
    func byteCapForcesMultipleRequests() async throws {
        let persistence = try await linkedBooks(4)
        let (c, counter) = client(persistence, retry: [], maxBytes: 600)
        _ = try await c.pushPositions()
        #expect(await counter.requestCount > 1)
        #expect(await counter.maxSendsPerOp == 1)
        // All four ops went out, none left pending, and every body respected the cap.
        #expect(await counter.sentIds.count == 4)
        #expect(try await persistence.claimPositionOpsForPush().isEmpty)
        #expect(await counter.bodySizes.allSatisfy { $0 <= 600 })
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

/// Records the body of each position push, then fails the request.
private final class FailingPushTransport: ShpindexHTTPTransport {
    private let bodies = OSAllocatedUnfairLock(initialState: [String]())
    var attempts: [String] { bodies.withLock { $0 } }
    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        let text = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        bodies.withLock { $0.append(text) }
        throw URLError(.notConnectedToInternet)
    }
}
