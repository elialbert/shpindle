// Purpose: Task 0137 — durability fixes in the preference sync client (deferred
// #119 P2s): pruned tombstones keep their rev, pref rows are durable before the
// feed cursor is committed, unrecorded local edits are re-queued after a crash,
// and the response size cap is enforced while streaming.

import Foundation
import Testing
@testable import Shpindle

@MainActor
private final class Device {
    let defaults: UserDefaults
    let stateDefaults: UserDefaults
    let server: ShpindexPrefsFakeServer
    let engine: ShpindexPrefsSync
    let http: ShpindexPrefsHTTP

    let durableFile: ShpindexPrefsDurableFile?

    init(server: ShpindexPrefsFakeServer = ShpindexPrefsFakeServer(), defaults: UserDefaults? = nil,
         stateDefaults: UserDefaults? = nil, durableFile: ShpindexPrefsDurableFile? = nil) {
        self.durableFile = durableFile
        let suite = "ShpindexPrefsDurability.\(UUID().uuidString)"
        self.defaults = defaults ?? UserDefaults(suiteName: suite)!
        self.stateDefaults = stateDefaults ?? UserDefaults(suiteName: suite + ".state")!
        self.server = server
        http = ShpindexPrefsHTTP(baseURL: URL(string: "https://prefs.test")!, token: "t",
                                 transport: ShpindexPrefsFakeTransport(server: server, device: "phone"))
        engine = ShpindexPrefsSync(prefsDefaults: self.defaults, stateDefaults: self.stateDefaults,
                                   durableFile: durableFile, deviceType: .phone, isBookOpen: { false }, observeDefaults: false)
    }

    /// A second launch of the same app: new engine on the same stores.
    func relaunched(stateDefaults: UserDefaults? = nil) -> Device {
        Device(server: server, defaults: defaults, stateDefaults: stateDefaults ?? self.stateDefaults, durableFile: durableFile)
    }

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
        let keys = (0..<(ShpindexPrefsState.maxPrunedRevs + 50)).map { "reader.k\($0)" }
        let retention = ShpindexPrefsState.Retention(keys: Set(keys), scopes: ["global"])
        var state = ShpindexPrefsState()
        for key in keys {
            state.applyPulled(ShpindexPulledPref(key: key, scope: "global", rev: 7, deleted: true, value: nil))
            state.pruneTombstones(for: [key], retaining: retention)
        }
        #expect(state.prunedRevs?.count == ShpindexPrefsState.maxPrunedRevs)
    }

    @Test func unknownKeysAndOtherScopesCannotCrowdOutCatalogKeys() {
        let retention = ShpindexPrefsState.Retention(keys: [clock], scopes: ["global", "device_type:phone"])
        var state = ShpindexPrefsState()
        // Far more unknown keys, and another device type's scope, than the cap.
        for index in 0..<(ShpindexPrefsState.maxPrunedRevs * 2) {
            let row = ShpindexPulledPref(key: "other.k\(index)", scope: "global", rev: 7, deleted: true, value: nil)
            state.applyPulled(row)
            state.pruneTombstones(for: [row.key], retaining: retention)
        }
        let tablet = ShpindexPulledPref(key: clock, scope: "device_type:tablet", rev: 3, deleted: true, value: nil)
        state.applyPulled(tablet)
        state.pruneTombstones(for: [clock], retaining: retention)
        #expect(state.prunedRevs?.isEmpty ?? true, "nothing outside the catalog and this device's scopes is kept")

        state.applyPulled(ShpindexPulledPref(key: clock, scope: "global", rev: 9, deleted: true, value: nil))
        state.pruneTombstones(for: [clock], retaining: retention)
        #expect(state.prunedRevs?[ShpindexPrefEntryID(scope: "global", key: clock)] == 9)
    }

    // MARK: 2. Pref rows are durable before the cursor commits

    private static func temporaryFile() -> ShpindexPrefsDurableFile {
        ShpindexPrefsDurableFile(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("ShpindexPrefsDurability-\(UUID().uuidString)", isDirectory: true))
    }

    private static let clockPage = #"""
    {"changes":[{"type":"pref","id":"global/reader.show_clock","rev":9,"deleted":false,
      "data":{"key":"reader.show_clock","scope":"global","value":false}}],
     "cursor":"i:ep1:t:9","epoch":"ep1","tenant_id":"t","has_more":false,"head_rev":9}
    """#

    @Test func prefRowsAreOnStableStorageBeforeTheCursorIsCommitted() async throws {
        let file = Self.temporaryFile()
        let phone = Device(durableFile: file)
        phone.engine.accountDidSignIn("acct")
        // The probe looks at the fsynced file, not at UserDefaults (which flushes later).
        let probe = CursorProbeStore { @Sendable in
            guard let data = file.read(account: "acct"),
                  let saved = try? JSONDecoder().decode(ShpindexPrefsState.self, from: data) else { return false }
            return saved.entries[ShpindexPrefEntryID(scope: "global", key: clock)]?.value == .bool(false)
        }
        let client = ShpindexInkSyncClient(baseURL: URL(string: "https://prefs.test")!, bearerToken: "t",
                                           transport: FixedPageTransport(body: Self.clockPage), store: probe,
                                           prefs: phone.engine)
        try await client.pullChanges()
        #expect(await probe.prefsDurableAtCursorCommit == true)
    }

    @Test func prefRowsSurviveACrashThatLostUnflushedUserDefaults() async throws {
        let file = Self.temporaryFile()
        let server = ShpindexPrefsFakeServer()
        let phone = Device(server: server, durableFile: file)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        let before = await server.headRev
        await server.serverSet(clock, .bool(false))
        #expect(phone.engine.receiveFeed(await server.feedRows(since: before), epoch: await server.epoch))

        // The crash: the cursor committed, but the defaults write never reached disk.
        let lost = UserDefaults(suiteName: "ShpindexPrefsDurability.lost.\(UUID().uuidString)")!
        let relaunched = phone.relaunched(stateDefaults: lost)
        relaunched.engine.setAccount("acct")
        #expect(relaunched.engine.hasStagedChanges, "the pulled row came back from the file")
        relaunched.engine.applyStaged(reason: .foreground)
        #expect(relaunched.local(clock) == .bool(false))
    }

    @Test func aStateThatCannotBeMadeDurableKeepsTheCursorUncommitted() async throws {
        // A file where the directory should be: the durable write fails.
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        let file = ShpindexPrefsDurableFile(directory: blocker.appendingPathComponent("sub", isDirectory: true))
        let phone = Device(durableFile: file)
        phone.engine.accountDidSignIn("acct")
        let probe = CursorProbeStore { @Sendable in true }
        let client = ShpindexInkSyncClient(baseURL: URL(string: "https://prefs.test")!, bearerToken: "t",
                                           transport: FixedPageTransport(body: Self.clockPage), store: probe,
                                           prefs: phone.engine)
        await #expect(throws: (any Error).self) { try await client.pullChanges() }
        #expect(await probe.prefsDurableAtCursorCommit == nil, "the cursor commit never ran")
    }

    @Test func aRetriedUnchangedPageIsStillMadeDurableBeforeTheCursorMayAdvance() async throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        let file = ShpindexPrefsDurableFile(directory: blocker.appendingPathComponent("sub", isDirectory: true))
        let server = ShpindexPrefsFakeServer()
        let phone = Device(server: server, durableFile: file)
        phone.engine.accountDidSignIn("acct")
        let before = await server.headRev
        await server.serverSet(clock, .bool(false))
        let rows = await server.feedRows(since: before)
        let epoch = await server.epoch

        #expect(phone.engine.receiveFeed(rows, epoch: epoch) == false, "the first durable write fails")
        // The disk problem clears; the same page comes again and changes nothing in memory.
        try FileManager.default.removeItem(at: blocker)
        #expect(phone.engine.receiveFeed(rows, epoch: epoch) == true)
        let saved = try #require(file.read(account: "acct"))
        let state = try JSONDecoder().decode(ShpindexPrefsState.self, from: saved)
        #expect(state.entries[ShpindexPrefEntryID(scope: "global", key: clock)]?.value == .bool(false))
    }

    @Test func aVeryLongAccountKeyStillGetsADurableFile() {
        let file = Self.temporaryFile()
        let account = String(repeating: "a", count: 400)
        #expect(file.write(Data("{}".utf8), account: account))
        #expect(file.read(account: account) == Data("{}".utf8))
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

    @Test func anEditMadeWhileARemoteValueIsStagedSurvivesACrashAndIsQueued() async throws {
        let theme = "reader.theme"
        let server = ShpindexPrefsFakeServer()
        let phone = Device(server: server)
        phone.engine.accountDidSignIn("acct")
        phone.edit(theme, .string("paper"))
        try await phone.sync()
        // Another device picks dark: staged here, not applied yet.
        let before = await server.headRev
        await server.serverSet(theme, .string("dark"))
        phone.engine.receiveFeed(await server.feedRows(since: before), epoch: await server.epoch)
        #expect(phone.engine.hasStagedChanges)
        #expect(phone.local(theme) == .string("paper"))

        // The user picks sepia; the app dies before the edit is recorded.
        phone.write(theme, .string("sepia"))

        let relaunched = phone.relaunched()
        relaunched.engine.setAccount("acct")
        #expect(relaunched.engine.state.pendingChanges().map(\.id.key) == [theme])
        relaunched.engine.applyStaged(reason: .foreground)
        #expect(relaunched.local(theme) == .string("sepia"), "the staged dark must not overwrite the newer edit")
        try await relaunched.sync()
        #expect(await server.value(theme) == .string("sepia"))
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

    @Test func aGlobalEditShadowedByADeviceTypeOverrideIsNotRequeuedOnEveryLaunch() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", scope: "device_type:phone", .string("dark"))
        var phone = Device(server: server)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        // The user picks sepia; it is stored globally but the phone override shadows it.
        phone.edit("reader.theme", .string("sepia"))
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("sepia"))
        let patches = await server.patchCount

        for _ in 0..<3 {
            phone = phone.relaunched()
            phone.engine.setAccount("acct")
            #expect(phone.engine.state.pendingChanges().isEmpty, "an acknowledged edit is not an unsent one")
            try await phone.sync()
        }
        #expect(await server.patchCount == patches, "no launch re-sends it")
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
