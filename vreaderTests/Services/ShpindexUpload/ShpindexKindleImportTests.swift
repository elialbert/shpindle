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

/// A real coordinator over the fake account endpoints and `UploadServer`.
@MainActor
private final class KindleFixture {
    let server = UploadServer(file: Data("0123456789".utf8))
    let transport: KindleTransport
    let coordinator: ShpindexSyncCoordinator
    private let directory = FileManager.default.temporaryDirectory.appending(path: "kindle-\(UUID().uuidString)")

    var importer: ShpindexKindleImport { ShpindexKindleImport(sync: coordinator) }

    init() {
        transport = KindleTransport(server: server)
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexKindleImportTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: transport, makeSync: { _, _ in {} },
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
    let account = AccountTransport()
    let server: UploadServer
    private(set) var uploadRequests: [ShpindexHTTPRequest] = []

    init(server: UploadServer) {
        self.server = server
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        guard request.url.path.hasPrefix("/v1/uploads") else { return try await account.send(request) }
        uploadRequests.append(request)
        return server.respond(request.method, request.url.path, request.headers, request.body)
    }
}
