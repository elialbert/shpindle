// Purpose: Kindle files after the on-device reader was removed (task 0033):
// signed in they go to Shpindex through the §10.2 upload, signed out they are
// refused, and an old Kindle library entry still decodes, opens to the
// unsupported notice and can be deleted.

import Foundation
import SwiftData
import Testing
@testable import vreader

@Suite("ShpindexKindleImport")
@MainActor
struct ShpindexKindleImportTests {
    /// The sha the fake server reports for its converted EPUB.
    private static let convertedSHA = String(repeating: "a", count: 64)

    @Test(arguments: ["mobi", "azw", "azw3", "prc", "AZW3"])
    func signedInSendsTheFileAndAcceptsTheConvertedEPUB(ext: String) async throws {
        let fixture = KindleFixture()
        fixture.server.bookSHA = Self.convertedSHA
        await fixture.signIn()

        let message = try await fixture.importer.upload(fixture.file(ext))

        #expect(message == ShpindexKindleImport.sentMessage)
        #expect(fixture.server.received == fixture.server.file)
        #expect(fixture.transport.uploadRequests.first?.method == "POST")
        #expect(fixture.transport.uploadRequests.allSatisfy { $0.headers["Authorization"] == "Bearer secret-token" })
    }

    @Test func signedOutIsRefusedWithoutAnyRequest() async throws {
        let fixture = KindleFixture()
        let file = try fixture.file("azw3")

        await #expect(throws: ImportError.kindleNeedsShpindex) { try await fixture.importer.upload(file) }
        await #expect(throws: ImportError.kindleNeedsShpindex) {
            try await ShpindexKindleImport(sync: nil).upload(file)
        }
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test func serverRefusalIsReportedAsRejected() async throws {
        let fixture = KindleFixture()
        fixture.server.finalStatus = 422
        await fixture.signIn()
        let file = try fixture.file("mobi")

        await #expect(throws: ImportError.kindleRejected) { try await fixture.importer.upload(file) }
    }

    @Test func emptyFileIsRefusedWithoutAnyRequest() async throws {
        let fixture = KindleFixture()
        await fixture.signIn()
        let file = try fixture.file("azw3", contents: Data())

        await #expect(throws: ImportError.self) { try await fixture.importer.upload(file) }
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func signOutCancelsThePatchInFlight() async throws {
        let fixture = KindleFixture()
        fixture.transport.holdPatch = true
        await fixture.signIn()
        let file = try fixture.file("azw3")
        let importer = fixture.importer
        let upload = Task { try await importer.upload(file) }
        await fixture.transport.patchHeld()

        await fixture.coordinator.signOut()

        #expect(fixture.transport.cancelledPatches == 1)
        await #expect(throws: CancellationError.self) { try await upload.value }
    }

    @Test(.timeLimit(.minutes(1)))
    func signOutDuringHashingCancelsTheImportBeforeAnyRequest() async throws {
        let fixture = KindleFixture()
        await fixture.signIn()
        let file = try fixture.file("azw3")
        let gate = TestGate()
        var importer = fixture.importer
        importer.willHash = { await gate.hold() }
        let upload = Task { [importer] in try await importer.upload(file) }
        await gate.reached()

        await fixture.coordinator.signOut()

        #expect(gate.wasCancelled)
        gate.release() // So a regression fails here instead of hanging.
        await #expect(throws: CancellationError.self) { try await upload.value }
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingDuringHashingShowsNoError() async throws {
        let fixture = KindleFixture()
        await fixture.signIn()
        let gate = TestGate()
        var importer = fixture.importer
        importer.willHash = { await gate.hold() }
        let viewModel = LibraryViewModel(persistence: MockLibraryPersistence(), importer: MockBookImporter())
        viewModel.importKindle = { [importer] in try await importer.upload($0) }
        let file = try fixture.file("azw3")
        let importing = Task { await viewModel.importFiles([file]) }
        await gate.reached()

        importing.cancel()
        await importing.value

        #expect(gate.wasCancelled)
        #expect(viewModel.errorMessage == nil)
        #expect(viewModel.noticeMessage == nil)
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test func nonRegularInputIsRefusedWithoutAnyRequest() async throws {
        let fixture = KindleFixture()
        await fixture.signIn()
        let directory = try fixture.file("mobi").deletingLastPathComponent().appending(path: "Folder.azw3")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)

        await #expect(throws: ImportError.fileNotReadable("Not a regular Kindle file")) {
            try await fixture.importer.upload(directory)
        }
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func hashingThatEndsWhileSignOutWaitsSendsNothing() async throws {
        let syncGate = TestGate()
        syncGate.releasesOnCancel = false
        let fixture = KindleFixture(sync: { await syncGate.hold() })
        await fixture.signIn()
        fixture.coordinator.requestInkSync(manual: true)
        await syncGate.reached()
        let hashGate = TestGate()
        hashGate.releasesOnCancel = false
        var importer = fixture.importer
        importer.willHash = { await hashGate.hold() }
        let file = try fixture.file("azw3")
        let upload = Task { [importer] in try await importer.upload(file) }
        await hashGate.reached()
        let signingOut = Task { await fixture.coordinator.signOut() }
        while fixture.coordinator.libraryAccount != nil { await Task.yield() }

        hashGate.release()

        await #expect(throws: CancellationError.self) { try await upload.value }
        #expect(fixture.transport.uploadRequests.isEmpty)
        syncGate.release()
        await signingOut.value
    }

    @Test func tokenRejectedByTheUploadAsksForSignIn() async throws {
        let fixture = KindleFixture()
        fixture.server.finalStatus = 401
        await fixture.signIn()
        let file = try fixture.file("azw3")

        await #expect(throws: ImportError.kindleNeedsShpindex) { try await fixture.importer.upload(file) }
        #expect(fixture.coordinator.requiresSignIn)
    }

    @Test(.timeLimit(.minutes(1)))
    func tokenRejectedElsewhereCancelsThePatchInFlight() async throws {
        let fixture = KindleFixture()
        fixture.transport.holdPatch = true
        await fixture.signIn()
        let file = try fixture.file("azw3")
        let importer = fixture.importer
        let upload = Task { try await importer.upload(file) }
        await fixture.transport.patchHeld()

        await #expect(throws: ShpindexSyncError.self) {
            _ = try await fixture.coordinator.sendLibrary(
                session: fixture.coordinator.librarySession, method: "GET",
                path: KindleTransport.rejectedPath
            )
        }

        await #expect(throws: CancellationError.self) { try await upload.value }
        #expect(fixture.transport.cancelledPatches == 1)
    }

    /// One case fails the size check, the other only the bound on reading.
    @Test func oversizedFileIsRefusedWithoutAnyRequest() async throws {
        let fixture = KindleFixture()
        await fixture.signIn()
        let file = try fixture.file("azw3")
        var importer = fixture.importer
        importer.maxBytes = 9

        await #expect(throws: ImportError.kindleRejected) { try await importer.upload(file) }
        await #expect(throws: ContentHasher.TooLarge.self) {
            try await ContentHasher.hash(fileAt: file, maxBytes: 9)
        }
        #expect(try await ContentHasher.hash(fileAt: file, maxBytes: 10).byteCount == 10)
        #expect(fixture.transport.uploadRequests.isEmpty)
    }

    @Test(arguments: [
        ("application/x-mobipocket-ebook", "mobi"),
        ("application/vnd.amazon.ebook", "azw"),
        ("application/vnd.amazon.mobi8-ebook", "azw3"),
        ("application/x-mobi8-ebook", "azw3"),
        ("Application/X-Mobipocket-Ebook", "mobi"),
    ])
    func opdsKindleMIMETypeReachesTheKindleRoute(mime: String, ext: String) async throws {
        let link = OPDSLink(rel: nil, href: "https://example.test/download/123", type: mime, title: nil)
        let importer = MockBookImporter()
        let viewModel = LibraryViewModel(persistence: MockLibraryPersistence(), importer: importer)
        var sent: [URL] = []
        viewModel.importKindle = {
            sent.append($0)
            return ShpindexKindleImport.sentMessage
        }
        // The name `OPDSEntryView` saves the download under.
        let downloaded = URL(fileURLWithPath: "/tmp/Title.\(link.downloadFileExtension)")

        await viewModel.importFiles([downloaded])

        #expect(link.downloadFileExtension == ext)
        #expect(sent == [downloaded])
        #expect(await importer.importedURLs.isEmpty)
    }

    @Test func libraryImportShowsTheNoticeAndKeepsKindleFilesAwayFromTheImporter() async throws {
        let importer = MockBookImporter()
        let viewModel = LibraryViewModel(persistence: MockLibraryPersistence(), importer: importer)
        viewModel.importKindle = { _ in ShpindexKindleImport.sentMessage }

        await viewModel.importFiles([URL(fileURLWithPath: "/tmp/book.mobi")])

        #expect(viewModel.noticeMessage == ShpindexKindleImport.sentMessage)
        #expect(viewModel.errorMessage == nil)
        #expect(await importer.importedURLs.isEmpty)
        viewModel.clearNotice()
        #expect(viewModel.noticeMessage == nil)
    }

    @Test func libraryImportSignedOutShowsWhyItWasRefused() async throws {
        let fixture = KindleFixture()
        let viewModel = LibraryViewModel(persistence: MockLibraryPersistence(), importer: MockBookImporter())
        let kindle = fixture.importer
        viewModel.importKindle = { try await kindle.upload($0) }

        await viewModel.importFiles([try fixture.file("azw3")])

        #expect(viewModel.errorMessage == ImportError.kindleNeedsShpindexMessage)
        #expect(viewModel.noticeMessage == nil)
    }

    @Test func existingKindleEntryStillLoadsOpensAsUnsupportedAndDeletes() async throws {
        let store = PersistenceActor(modelContainer: try ModelContainer(
            for: Schema(SchemaV12.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        ))
        let fingerprint = try #require(DocumentFingerprint.validated(
            contentSHA256: Self.convertedSHA, fileByteCount: 10, format: .azw3
        ))
        _ = try await store.insertBook(.init(
            fingerprintKey: fingerprint.canonicalKey, title: "Old Kindle Book", author: nil, coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: .init(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil),
            detectedEncoding: nil, addedAt: Date()
        ))
        let viewModel = LibraryViewModel(persistence: store)

        await viewModel.loadBooks()
        let book = try #require(viewModel.books.first)
        let format = try #require(BookFormat(rawValue: book.format))
        #expect(ReaderEngine.resolve(format: format) == .unsupportedKindle)

        await viewModel.deleteBook(fingerprintKey: book.fingerprintKey)
        #expect(viewModel.errorMessage == nil)
        #expect(try await store.fetchAllLibraryBooks().isEmpty)
    }
}

/// Suspends its caller until released or, if `releasesOnCancel`, cancelled.
@MainActor
private final class TestGate {
    var releasesOnCancel = true
    private(set) var wasCancelled = false
    private var held: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func hold() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                held = continuation
                waiter?.resume()
                waiter = nil
            }
        } onCancel: {
            Task { @MainActor in
                self.wasCancelled = true
                if self.releasesOnCancel { self.release() }
            }
        }
    }

    /// Returns once a caller is suspended.
    func reached() async {
        guard held == nil else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// A real coordinator over the fake account endpoints and `UploadServer`.
@MainActor
private final class KindleFixture {
    let server = UploadServer(file: Data("0123456789".utf8))
    let transport: KindleTransport
    let coordinator: ShpindexSyncCoordinator
    private let directory = FileManager.default.temporaryDirectory.appending(path: "kindle-\(UUID().uuidString)")

    var importer: ShpindexKindleImport { ShpindexKindleImport(sync: coordinator) }

    init(sync: @escaping ShpindexSyncCoordinator.Sync = {}) {
        transport = KindleTransport(server: server)
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexKindleImportTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: transport, makeSync: { _, _ in sync },
            prepareAccount: { _, _ in true }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func file(_ ext: String, contents: Data? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "Book.\(ext)")
        try (contents ?? server.file).write(to: url)
        return url
    }

    func signIn() async {
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
    }
}

@MainActor
private final class KindleTransport: ShpindexHTTPTransport {
    /// Answers 401, like any request made with a revoked token.
    static let rejectedPath = "/v1/rejected"
    let account = AccountTransport()
    let server: UploadServer
    private(set) var uploadRequests: [ShpindexHTTPRequest] = []
    /// Parks the next PATCH until its task is cancelled, like URLSession.
    var holdPatch = false
    private(set) var cancelledPatches = 0
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    init(server: UploadServer) {
        self.server = server
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        if request.url.path == Self.rejectedPath { return .init(statusCode: 401, body: Data()) }
        guard request.url.path.hasPrefix("/v1/uploads") else { return try await account.send(request) }
        uploadRequests.append(request)
        if request.method == "PATCH", holdPatch {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    held = continuation
                    heldWaiter?.resume()
                    heldWaiter = nil
                }
            } onCancel: {
                Task { @MainActor in
                    self.held?.resume()
                    self.held = nil
                }
            }
            cancelledPatches += 1
            throw URLError(.cancelled)
        }
        return server.respond(request.method, request.url.path, request.headers, request.body)
    }

    /// Returns once a PATCH is parked.
    func patchHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }
}
