// Purpose: Task 0137 — durability fixes in the preference sync client (deferred
// #119 P2s): pruned tombstones keep their rev, pref rows are durable before the
// feed cursor is committed, unrecorded local edits are re-queued after a crash,
// and the response size cap is enforced while streaming.

import Foundation
import Testing
@testable import vreader

@MainActor
private final class Device {
    let defaults: UserDefaults
    let stateDefaults: UserDefaults
    let server: ShpindexPrefsFakeServer
    let engine: ShpindexPrefsSync
    let http: ShpindexPrefsHTTP

    init(server: ShpindexPrefsFakeServer = ShpindexPrefsFakeServer(), defaults: UserDefaults? = nil,
         stateDefaults: UserDefaults? = nil) {
        let suite = "ShpindexPrefsDurability.\(UUID().uuidString)"
        self.defaults = defaults ?? UserDefaults(suiteName: suite)!
        self.stateDefaults = stateDefaults ?? UserDefaults(suiteName: suite + ".state")!
        self.server = server
        http = ShpindexPrefsHTTP(baseURL: URL(string: "https://prefs.test")!, token: "t",
                                 transport: ShpindexPrefsFakeTransport(server: server, device: "phone"))
        engine = ShpindexPrefsSync(prefsDefaults: self.defaults, stateDefaults: self.stateDefaults,
                                   deviceType: .phone, isBookOpen: { false }, observeDefaults: false)
    }

    /// A second launch of the same app: new engine on the same stores.
    func relaunched() -> Device { Device(server: server, defaults: defaults, stateDefaults: stateDefaults) }

    func write(_ key: String, _ value: ShpindexJSONValue) {
        ShpindexPrefCatalog.descriptor(for: key)!.write(value, defaults)
    }

    func edit(_ key: String, _ value: ShpindexJSONValue) {
        write(key, value)
        engine.localDefaultsDidChange()
    }

    func local(_ key: String) -> ShpindexJSONValue { ShpindexPrefCatalog.descriptor(for: key)!.read(defaults) }
    func sync() async throws { try await engine.syncBeforePull(http) }
}

private let clock = "reader.show_clock"

@Suite("Prefs sync durability (task 0137)")
@MainActor
struct ShpindexPrefsDurabilityTests {
    // MARK: 1. Tombstone pruning keeps the rev

    @Test func editAfterAPrunedRemoteDeleteSendsTheTombstonesRev() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet(clock, .bool(false))
        let phone = Device(server: server)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)

        // Another device deletes the key; the phone pulls it and applies (prunes) it.
        let before = await server.headRev
        await server.serverSet(clock, nil)
        let tombstoneRev = await server.headRev
        phone.engine.receiveFeed(await server.feedRows(since: before), epoch: await server.epoch)
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.engine.state.entries.isEmpty, "the settled tombstone is pruned")
        #expect(phone.local(clock) == .bool(true))

        phone.edit(clock, .bool(false))
        #expect(phone.engine.state.pendingChanges().first?.baseRev == tombstoneRev)
        try await phone.sync()
        #expect(await server.value(clock) == .bool(false), "the edit wins instead of losing to the tombstone")
        #expect(phone.engine.state.pendingChanges().isEmpty)
    }

    @Test func prunedRevsStayBounded() {
        var state = ShpindexPrefsState()
        for index in 0..<(ShpindexPrefsState.maxPrunedRevs + 50) {
            let row = ShpindexPulledPref(key: "reader.k\(index)", scope: "global", rev: 7, deleted: true, value: nil)
            state.applyPulled(row)
            state.pruneTombstones(for: [row.key])
        }
        #expect(state.prunedRevs?.count == ShpindexPrefsState.maxPrunedRevs)
    }

    // MARK: 2. Pref rows are durable before the cursor commits

    @Test func prefRowsAreSavedBeforeTheCursorIsCommitted() async throws {
        let suite = "ShpindexPrefsDurability.cursor.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let phone = Device(stateDefaults: defaults)
        phone.engine.accountDidSignIn("acct")
        let stateKey = ShpindexPrefsSync.stateKeyPrefix + "acct"
        let probe = CursorProbeStore { @Sendable in
            guard let data = UserDefaults(suiteName: suite)?.data(forKey: stateKey),
                  let saved = try? JSONDecoder().decode(ShpindexPrefsState.self, from: data) else { return false }
            return saved.entries[ShpindexPrefEntryID(scope: "global", key: clock)]?.value == .bool(false)
        }
        let page = #"""
        {"changes":[{"type":"pref","id":"global/reader.show_clock","rev":9,"deleted":false,
          "data":{"key":"reader.show_clock","scope":"global","value":false}}],
         "cursor":"i:ep1:t:9","epoch":"ep1","tenant_id":"t","has_more":false,"head_rev":9}
        """#
        let client = ShpindexInkSyncClient(baseURL: URL(string: "https://prefs.test")!, bearerToken: "t",
                                           transport: FixedPageTransport(body: page), store: probe,
                                           prefs: phone.engine)
        try await client.pullChanges()
        #expect(await probe.prefsDurableAtCursorCommit == true)
    }

    // MARK: 3. An edit lost between the UserDefaults write and the pending entry

    @Test func aLocalEditThatNeverGotItsPendingEntryIsRequeuedAfterRelaunch() async throws {
        let phone = Device()
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()

        // The setting reached UserDefaults, then the app died before it was recorded.
        phone.write(clock, .bool(false))
        #expect(phone.engine.state.pendingChanges().isEmpty)

        let relaunched = phone.relaunched()
        relaunched.engine.setAccount("acct")
        #expect(relaunched.engine.state.pendingChanges().map(\.id.key) == [clock])
        try await relaunched.sync()
        #expect(await phone.server.value(clock) == .bool(false))
    }

    @Test func relaunchWithNothingUnsentOrOnlyStagedValuesQueuesNothing() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = Device(server: server)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        phone.edit(clock, .bool(false))
        try await phone.sync()
        // Another device changes it; the phone has staged but not applied the value.
        let before = await server.headRev
        await server.serverSet(clock, .bool(true))
        phone.engine.receiveFeed(await server.feedRows(since: before), epoch: await server.epoch)
        #expect(phone.engine.hasStagedChanges)

        let relaunched = phone.relaunched()
        relaunched.engine.setAccount("acct")
        #expect(relaunched.engine.state.pendingChanges().isEmpty)
    }

    // MARK: 4. Response cap enforced while streaming

    @Test func anOversizedResponseIsRefusedWhileStreaming() async throws {
        let transport = FloodTransport()
        let http = ShpindexPrefsHTTP(baseURL: URL(string: "https://prefs.test")!, token: "t", transport: transport)
        await #expect(throws: ShpindexSyncError.self) { _ = try await http.send("GET", "/v1/prefs") }
        let chunk = FloodTransport.chunkSize
        let delivered = await transport.delivered
        #expect(delivered * chunk <= ShpindexPrefsSync.maxResponseBytes + chunk, "stopped right after the cap")
        #expect(delivered < FloodTransport.totalChunks)
        #expect(await transport.usedBufferedSend == false, "never buffered whole through send")
    }
}

// MARK: - Stubs

/// `InkPersisting` stub that only knows the own-feed commit, and reports whether the
/// prefs rows were already durable when the cursor commit ran.
private actor CursorProbeStore: InkPersisting {
    private let probe: @Sendable () -> Bool
    private(set) var prefsDurableAtCursorCommit: Bool?

    init(probe: @escaping @Sendable () -> Bool) { self.probe = probe }

    func applyIncrementalSyncPull(_ batch: InkPullChangeBatch) async throws { prefsDurableAtCursorCommit = probe() }
    func fetchInkSyncState() async throws -> InkSyncCursorState {
        InkSyncCursorState(syncCursor: nil, syncEpoch: nil, tenantId: nil, teamCursor: nil, headRev: 0, teamHeadRev: 0)
    }

    func fetchLiveInkAnnotations(bookFingerprintKey: String, bookId: String?, fileSha256: String?) async throws -> [InkAnnotationRecord] { [] }
    func saveLocalInkUpsert(_ record: InkAnnotationRecord) async throws -> InkOutboxOpRecord { throw CancellationError() }
    func saveLocalInkDelete(annotationId: UUID, bookFingerprintKey: String, bookId: String?, fileSha256: String?) async throws -> InkOutboxOpRecord? { nil }
    func fetchAllInkAnnotations(includeDeleted: Bool) async throws -> [InkAnnotationRecord] { [] }
    func fetchInkAnnotation(id: UUID) async throws -> InkAnnotationRecord? { nil }
    func fetchTeammateInkAnnotations(bookFingerprintKey: String?, bookId: String?, fileSha256: String?) async throws -> [TeammateInkAnnotationRecord] { [] }
    func fetchAllTeammateInkAnnotations() async throws -> [TeammateInkAnnotationRecord] { [] }
    func fetchPendingInkOutboxOps() async throws -> [InkOutboxOpRecord] { [] }
    func fetchSyncedBooks() async throws -> [ShpindexBookRecord] { [] }
    func upsertSyncedBooks(_ books: [ShpindexBookRecord]) async throws {}
    func applyPushApplied(opId: UUID, annotationId: UUID, newRev: Int64, resolvedBookId: String?) async throws {}
    func applyPushAdoptEntity(opId: UUID, entity: InkAnnotationRecord) async throws {}
    func applyPushGone(opId: UUID, annotationId: UUID) async throws {}
    func clearRejectedOutboxOp(opId: UUID) async throws {}
    func applyIncrementalTeamPull(_ batch: TeamInkChangeBatch) async throws {}
    func replaceTeammateInkSnapshot(records: [TeammateInkAnnotationRecord], cursor: String, headRev: Int64) async throws {}
    func applyPrunedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyTenantChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyTenantAndEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
}

private struct FixedPageTransport: ShpindexHTTPTransport {
    let body: String
    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
    }
}

/// A server that streams far more than the cap, one chunk at a time.
private actor FloodTransport: ShpindexHTTPTransport {
    static let chunkSize = 1024 * 1024
    static let totalChunks = 64
    private(set) var delivered = 0
    private(set) var usedBufferedSend = false

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        usedBufferedSend = true
        return ShpindexHTTPResponse(statusCode: 200, body: Data(count: Self.chunkSize * Self.totalChunks))
    }

    nonisolated func receive(_ request: ShpindexHTTPRequest, into receive: @escaping ShpindexStreamReceiver) async throws {
        try await receive(.response(ShpindexHTTPResponse(statusCode: 200)))
        let chunk = Data(count: Self.chunkSize)
        for _ in 0..<Self.totalChunks {
            await count()
            try await receive(.bytes(chunk))
        }
    }

    private func count() { delivered += 1 }
}
