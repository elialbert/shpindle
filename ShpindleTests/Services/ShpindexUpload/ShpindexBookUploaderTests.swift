// Purpose: End-to-end tests for the background book uploader (task 0029):
// backfill on sign-in, import trigger, dedupe linking, sign-out cancel, account
// switch, backoff and permanent failures. Real coordinator, in-memory store,
// in-memory §10.2 server (`UploadServer`).

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("ShpindexBookUploader")
@MainActor
struct ShpindexBookUploaderTests {
    @Test func signInBackfillUploadsAndLinksLocalBook() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()

        #expect(fixture.server.received == fixture.server.file)
        #expect(try await fixture.isLinked())
        #expect(fixture.uploader.pendingCount == 0)
        let uploads = fixture.transport.uploadRequests
        #expect(uploads.map(\.method) == ["POST", "PATCH", "PATCH", "PATCH"])
        #expect(uploads.allSatisfy { $0.headers["Authorization"] == "Bearer secret-token" })
        #expect(uploads.allSatisfy { $0.url.host() == "example.test" && $0.url.scheme == "https" })
    }

    @Test func serverCopyIsLinkedWithoutUploadingBytes() async throws {
        let fixture = try await UploaderFixture()
        fixture.server.exists = true
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()

        #expect(fixture.transport.uploadRequests.map(\.method) == ["POST"])
        #expect(try await fixture.isLinked())
    }

    @Test func alreadyLinkedBooksAreNotBackfilled() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        await fixture.signIn()
        try await fixture.store.linkShpindexLibraryBook(
            fixture.serverBook(), fingerprint: fixture.server.fingerprint, accountKey: fixture.accountKey()
        )
        fixture.coordinator.requestSync()
        await fixture.drain()

        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test func importWhileSignedInUploads() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        try await fixture.addBook()
        await fixture.uploader.bookImported(fixture.key)?.value
        await fixture.drain()

        #expect(try await fixture.isLinked())
    }

    @Test func booksDownloadedFromShpindexAreNotQueuedOnImport() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        try await fixture.addBook(source: .shpindex)
        await fixture.uploader.bookImported(fixture.key)?.value
        await fixture.drain()

        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test func nothingUploadsWhileSignedOut() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        #expect(fixture.uploader.bookImported(fixture.key) == nil)
        fixture.uploader.resume()
        await fixture.drain()

        #expect(fixture.transport.requests.isEmpty)
    }

    @Test func signOutCancelsInFlightUploadAndSameAccountResumes() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        fixture.transport.holdPatch = true
        await fixture.signIn()
        await fixture.transport.patchHeld()
        let account = try fixture.accountKey()

        await fixture.coordinator.signOut()
        await fixture.drain()

        #expect(fixture.transport.cancelledPatches == 1)
        #expect(fixture.uploader.pendingCount == 0)
        #expect(try fixture.queue.load(accountKey: account).entries.map(\.uploadID) == ["u-1"])
        let afterSignOut = fixture.transport.uploadRequests.count

        fixture.transport.holdPatch = false
        await fixture.signIn()
        await fixture.drain()

        let resumed = fixture.transport.uploadRequests.dropFirst(afterSignOut)
        #expect(resumed.first.map { "\($0.method) \($0.url.path)" } == "HEAD /v1/uploads/u-1")
        #expect(!resumed.contains { $0.method == "POST" })
        #expect(try await fixture.isLinked())
    }

    @Test func otherAccountNeverUploadsTheFirstAccountsQueuedBook() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        fixture.transport.holdPatch = true
        await fixture.signIn()
        await fixture.transport.patchHeld()
        let first = try fixture.accountKey()
        await fixture.coordinator.signOut()
        await fixture.drain()

        fixture.transport.holdPatch = false
        let before = fixture.transport.uploadRequests.count
        await fixture.switchAccount()
        await fixture.drain()

        #expect(try fixture.accountKey() != first)
        #expect(fixture.transport.uploadRequests.count == before)
        #expect(try fixture.queue.load(accountKey: first).entries.map(\.uploadID) == ["u-1"])
        #expect(try fixture.queue.load(accountKey: fixture.accountKey()).entries.isEmpty)
        #expect(try await !fixture.isLinked())
    }

    @Test func otherAccountNeverReuploadsTheFirstAccountsLinkedBook() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()
        #expect(try await fixture.isLinked())
        await fixture.coordinator.signOut()

        let before = fixture.transport.uploadRequests.count
        await fixture.switchAccount()
        await fixture.drain()

        // The switch reset the links, but the book stays the first account's.
        #expect(try await !fixture.isLinked())
        #expect(fixture.transport.uploadRequests.count == before)
        #expect(fixture.uploader.pendingCount == 0)
    }

    @Test func urlSessionCancellationOnSignOutLeavesNoRetry() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        fixture.transport.holdPatch = true
        fixture.transport.cancelError = URLError(.cancelled)
        await fixture.signIn()
        await fixture.transport.patchHeld()
        let account = try fixture.accountKey()

        await fixture.coordinator.signOut()
        await fixture.drain()

        let entry = try #require(try fixture.queue.load(accountKey: account).entries.first)
        #expect(fixture.transport.cancelledPatches == 1)
        #expect(entry.attempts == 0)
        #expect(entry.notBefore == nil)
        #expect(!entry.failed)
        #expect(!fixture.uploader.retryScheduled)
    }

    @Test(.timeLimit(.minutes(1)))
    func unsaveableQueueCannotLoopAfterLinking() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        try await fixture.addBook()
        let account = try fixture.accountKey()
        var state = try fixture.queue.load(accountKey: account)
        state.enqueue(fixture.key)
        try fixture.queue.save(state, accountKey: account)
        try fixture.queue.saveOwners([fixture.key: ShpindexUploadQueueStore.ownerID(account)])
        let directory = fixture.queue.directory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory)
        defer { _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory) }

        fixture.coordinator.requestSync()
        await fixture.drain()
        fixture.coordinator.requestSync()
        await fixture.drain()

        // The entry could not be removed, yet it was uploaded once and is not retried.
        #expect(try fixture.queue.load(accountKey: account).entries.map(\.fingerprintKey) == [fixture.key])
        #expect(fixture.transport.uploadRequests.filter { $0.method == "POST" }.count == 1)
        #expect(try await fixture.isLinked())
    }

    @Test func unexpectedServerAnswerIsRetriedNotFailed() async throws {
        let fixture = try await UploaderFixture()
        fixture.server.postOverride = .init(statusCode: 200, body: Data("<html>portal</html>".utf8))
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()

        let entry = try #require(try fixture.queue.load(accountKey: fixture.accountKey()).entries.first)
        #expect(!entry.failed)
        #expect(entry.attempts == 1)
        #expect(fixture.uploader.failedCount == 0)
        #expect(fixture.uploader.retryScheduled)
    }

    @Test func importRacingSignOutIsNotQueued() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        let account = try fixture.accountKey()
        try await fixture.addBook()

        let queued = fixture.uploader.bookImported(fixture.key)
        await fixture.coordinator.signOut()
        await queued?.value
        await fixture.drain()

        #expect(queued != nil)
        #expect(try fixture.queue.load(accountKey: account).entries.isEmpty)
        #expect(fixture.uploader.pendingCount == 0)
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test func corruptOwnersFileBlocksUploadsInsteadOfResetting() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook()
        try fixture.corruptOwners()
        await fixture.signIn()
        await fixture.drain()

        #expect(fixture.transport.uploadRequests.isEmpty)
        #expect(throws: (any Error).self) { try fixture.queue.loadOwners() }
        // The sweep did not finish, so it runs again once ownership is readable.
        #expect(try !fixture.queue.load(accountKey: fixture.accountKey()).backfilled)
    }

    @Test func unreadableOwnersKeepQueuedBookForRetry() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        try await fixture.addBook()
        let account = try fixture.accountKey()
        var state = try fixture.queue.load(accountKey: account)
        state.enqueue(fixture.key)
        try fixture.queue.save(state, accountKey: account)
        try fixture.corruptOwners()

        fixture.coordinator.requestSync()
        await fixture.drain()

        let entry = try #require(try fixture.queue.load(accountKey: account).entries.first)
        #expect(entry.fingerprintKey == fixture.key)
        #expect(entry.attempts == 1)
        #expect(!entry.failed)
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test func bookLinkedOutsideTheUploaderStaysWithItsAccount() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        try await fixture.addBook()
        // Linked by the library client (0025), so the uploader never claimed it.
        try await fixture.store.linkShpindexLibraryBook(
            fixture.serverBook(), fingerprint: fixture.server.fingerprint, accountKey: fixture.accountKey()
        )
        await fixture.coordinator.signOut()

        await fixture.switchAccount()
        await fixture.drain()

        #expect(try await !fixture.isLinked())
        #expect(fixture.transport.uploadRequests.isEmpty)
        #expect(try fixture.queue.load(accountKey: fixture.accountKey()).entries.isEmpty)
    }

    @Test func importWhileSignInIsRequiredIsNotClaimed() async throws {
        let fixture = try await UploaderFixture()
        await fixture.signIn()
        await fixture.drain()
        fixture.server.failStatus = 401
        _ = try? await fixture.coordinator.sendLibrary(
            session: fixture.coordinator.librarySession, method: "HEAD", path: "/v1/uploads/u-1"
        )
        #expect(fixture.coordinator.requiresSignIn)
        #expect(fixture.coordinator.account != nil)

        try await fixture.addBook()
        #expect(fixture.uploader.bookImported(fixture.key) == nil)
        #expect(try fixture.queue.loadOwners()[fixture.key] == nil)
    }

    @Test func downloadedBooksAreLeftOutOfTheSweep() async throws {
        let fixture = try await UploaderFixture()
        try await fixture.addBook(source: .shpindex)
        await fixture.signIn()
        await fixture.drain()

        #expect(try await fixture.store.shpindexUploadBacklog().isEmpty)
        #expect(fixture.transport.uploadRequests.isEmpty)
        #expect(try fixture.queue.loadOwners().isEmpty)
    }

    @Test func transientFailureBacksOffQuietly() async throws {
        let fixture = try await UploaderFixture()
        fixture.server.failStatus = 500
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()

        let entry = try #require(try fixture.queue.load(accountKey: fixture.accountKey()).entries.first)
        #expect(entry.attempts == 1)
        #expect(entry.notBefore == fixture.now.addingTimeInterval(1))
        #expect(!entry.failed)
        #expect(fixture.uploader.pendingCount == 1)
        #expect(fixture.coordinator.lastError == nil)
        #expect(fixture.uploader.retryScheduled)

        fixture.coordinator.requestSync()
        await fixture.drain()
        #expect(fixture.transport.uploadRequests.count == 1)
    }

    @Test func refusedBookIsCountedAndNotRetried() async throws {
        let fixture = try await UploaderFixture()
        fixture.server.finalStatus = 422
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()
        #expect(fixture.uploader.failedCount == 1)
        #expect(fixture.uploader.pendingCount == 0)

        let sent = fixture.transport.uploadRequests.count
        fixture.coordinator.requestSync()
        await fixture.drain()
        #expect(fixture.transport.uploadRequests.count == sent)
    }

    @Test func refusedBookClearsFromTheCountOnceItsBookIsDeleted() async throws {
        let fixture = try await UploaderFixture()
        fixture.server.finalStatus = 422
        try await fixture.addBook()
        await fixture.signIn()
        await fixture.drain()
        #expect(fixture.uploader.failedCount == 1)

        try await fixture.store.deleteBook(fingerprintKey: fixture.key)
        fixture.coordinator.requestSync()
        await fixture.drain()

        #expect(fixture.uploader.failedCount == 0)
        #expect(try fixture.queue.load(accountKey: fixture.accountKey()).entries.isEmpty)
    }

    @Test func importingARefusedBookAgainClearsTheRefusal() {
        var state = ShpindexUploadQueueState()
        state.enqueue("epub:a:1")
        state.update("epub:a:1") { $0.failed = true; $0.attempts = 3 }

        state.enqueue("epub:a:1")

        #expect(state.entries.count == 1)
        #expect(state.entries[0].failed == false)
        #expect(state.entries[0].attempts == 0)
    }

    @Test func backoffDoublesWithCapAndHonoursRetryAfter() async throws {
        let fixture = try await UploaderFixture()
        let error = ShpindexSyncError.httpError(statusCode: 500, message: "")
        #expect([1, 2, 3, 9, 20].map { fixture.uploader.backoff(after: $0, error: error) } == [1, 2, 4, 256, 300])
        let retry = ShpindexSyncError.retryAfter(statusCode: 429, delay: .seconds(42))
        #expect(fixture.uploader.backoff(after: 1, error: retry) == 42)
    }

    @Test func filenameIsPlain() {
        #expect(ShpindexBookUploader.filename("a/b\\c:d\n") == "abcd.epub")
        #expect(ShpindexBookUploader.filename("  ") == "book.epub")
    }
}

@MainActor
private final class UploaderFixture {
    let server = UploadServer(file: Data("0123456789".utf8))
    let transport: UploadTransport
    let coordinator: ShpindexSyncCoordinator
    let store: PersistenceActor
    let queue: ShpindexUploadQueueStore
    let uploader: ShpindexBookUploader
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var key: String { server.fingerprint.canonicalKey }

    init() async throws {
        transport = UploadTransport(server: server)
        let store = PersistenceActor(modelContainer: try ModelContainer(
            for: Schema(SchemaV18.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        ))
        self.store = store
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexBookUploaderTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: transport, makeSync: { _, _ in {} },
            prepareAccount: { key, reset in try await store.prepareInkSyncAccount(key, reset: reset) }
        )
        queue = ShpindexUploadQueueStore(
            directory: FileManager.default.temporaryDirectory.appending(path: "uploads-\(UUID().uuidString)")
        )
        let file = server.url
        let now = now
        uploader = ShpindexBookUploader(
            sync: coordinator, store: store, queue: queue,
            // A backoff timer that never fires on its own; tests assert it was armed.
            wait: { _ in try await Task.sleep(for: .seconds(86_400)) },
            now: { now }, jitter: { 1 }, maxChunkSize: 4, locate: { _, _ in file }
        )
        coordinator.attachUploads(uploader)
    }

    func addBook(source: ImportSource = .filesApp) async throws {
        _ = try await store.insertBook(.init(
            fingerprintKey: key, title: "Book", author: nil, coverImagePath: nil,
            fingerprint: server.fingerprint,
            provenance: .init(source: source, importedAt: now, originalURLBookmarkData: nil),
            addedAt: now
        ))
    }

    func corruptOwners() throws {
        try FileManager.default.createDirectory(at: queue.directory, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: queue.directory.appending(path: "owners.json"))
    }

    /// Signs in as a different user on the same server.
    func switchAccount() async {
        transport.account.userID = "5b0f3c55-8a51-4b1e-9d83-0c7a2f0e6d11"
        transport.account.token = "other-token"
        await signIn()
    }

    /// Signs in the way the account screen does: sign in, then request a sync.
    func signIn() async {
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        if coordinator.needsInkResetConfirmation { await coordinator.confirmInkReset() }
        coordinator.requestSync()
    }

    func drain() async {
        await uploader.idle()
    }

    func accountKey() throws -> String {
        try #require(coordinator.account).tokenKey
    }

    func isLinked() async throws -> Bool {
        let candidate = try await store.shpindexUploadCandidate(key)
        let backlog = try await store.shpindexUploadBacklog()
        return candidate == nil && backlog.isEmpty
    }

    func serverBook() throws -> ShpindexLibraryBook {
        let data = Data(server.bookJSON.utf8)
        struct Envelope: Decodable { let book: ShpindexLibraryBook }
        return try JSONDecoder().decode(Envelope.self, from: data).book
    }
}

/// Account endpoints come from `AccountTransport`; `/v1/uploads` from `UploadServer`.
/// `holdPatch` parks the next PATCH until its task is cancelled, like URLSession.
@MainActor
private final class UploadTransport: ShpindexHTTPTransport {
    let account = AccountTransport()
    let server: UploadServer
    var requests: [ShpindexHTTPRequest] = []
    var holdPatch = false
    /// What a cancelled held PATCH throws; URLSession throws `URLError(.cancelled)`.
    var cancelError: any Error = CancellationError()
    private(set) var cancelledPatches = 0
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?
    var uploadRequests: [ShpindexHTTPRequest] { requests.filter { $0.url.path.hasPrefix("/v1/uploads") } }

    init(server: UploadServer) {
        self.server = server
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        guard request.url.path.hasPrefix("/v1/uploads") else { return try await account.send(request) }
        requests.append(request)
        if request.method == "PATCH", holdPatch {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    held = continuation
                    heldWaiter?.resume()
                    heldWaiter = nil
                }
            } onCancel: {
                Task { @MainActor in self.releaseHeld() }
            }
            cancelledPatches += 1
            throw cancelError
        }
        return server.respond(request.method, request.url.path, request.headers, request.body)
    }

    /// Returns once a PATCH is parked.
    func patchHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    private func releaseHeld() {
        held?.resume()
        held = nil
    }
}
