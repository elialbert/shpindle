// Purpose: Task 0238 — a teammate's new note reaches the update center through the real
// team feed (the dev Shpindex): user A writes a highlight with a note on this device's
// persistence and syncs (the production push), and user B's `pullTeamChanges` against the
// real `/v1/team/changes` records one update row for the book. Then the 0238 case: B's
// next client has a team cursor but no high-water mark (a phone that just updated from a
// build without one) and its last sync before A's next note: that note is announced too.
// Runs only when the test runner gets credentials through the environment (see
// ShpindexAnnotationReplyE2ETests); CI has none and skips. Never put credentials in the repo.

import CryptoKit
import Foundation
import Testing
@testable import Shpindle

private enum TeamNotesE2EEnv {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var aToken: String? { env["E2E_A_TOKEN"] }
    static var bToken: String? { env["E2E_B_TOKEN"] }
    static var available: Bool { url != nil && [aToken, bToken].allSatisfy { !($0 ?? "").isEmpty } }
}

@Suite("Teammate notes reach the update center — e2e against dev Shpindex (task 0238)", .serialized,
       .enabled(if: TeamNotesE2EEnv.available, "needs e2e credentials in the environment"))
struct ShpindexTeamNotesE2ETests {

    @Test("A's new note shows on B's update center, also on B's first pull after an app update")
    func teammateNoteReachesUpdateCenter() async throws {
        let server = try #require(TeamNotesE2EEnv.url)
        let tokenA = try #require(TeamNotesE2EEnv.aToken)
        let tokenB = try #require(TeamNotesE2EEnv.bToken)
        TeamUpdateNoteStore.standard.clearAll()
        UserDefaults.standard.removeObject(forKey: UpdateCategory.teammates.defaultsKey)

        let file = try #require(Bundle.main.url(
            forResource: "mini-epub3", withExtension: "epub", subdirectory: "DebugFixtures"))
        let data = try Data(contentsOf: file)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fingerprint = DocumentFingerprint(contentSHA256: sha, fileByteCount: Int64(data.count), format: .epub)
        let bookA = try await ShpindexBookUpload(send: sender(server, tokenA)).run(
            file: file, fingerprint: fingerprint, filename: "mini-epub3.epub", resume: nil, onSession: { _ in })
        let bookB = try await ShpindexBookUpload(send: sender(server, tokenB)).run(
            file: file, fingerprint: fingerprint, filename: "mini-epub3.epub", resume: nil, onSession: { _ in })
        let meA = try #require(ShpindexTeamWire.currentMember(from: try await get(server, tokenA, "/v1/team")))
        let meB = try #require(ShpindexTeamWire.currentMember(from: try await get(server, tokenB, "/v1/team")))
        let nameA = meA.username ?? "A teammate"

        let deviceA = try await device(bookA, fingerprint, account: "e2e-a-0238")
        let deviceB = try await device(bookB, fingerprint, account: "e2e-b-0238")
        let syncA = ShpindexInkSyncClient(baseURL: server, bearerToken: tokenA, store: deviceA, ownUserId: meA.id)
        let syncB = ShpindexInkSyncClient(baseURL: server, bearerToken: tokenB, store: deviceB, ownUserId: meB.id)
        let ownerB = try await deviceB.fetchInkSyncState().ownerKey ?? ""
        let markKey = ShpindexInkSyncClient.teamMarkKeyPrefix + ownerB
        UserDefaults.standard.removeObject(forKey: markKey)
        _ = try await syncA.syncAll()
        // B joins: the first team pull is the silent baseline.
        _ = try await syncB.pullTeamChanges()
        #expect(await deviceB.fetchUpdateEntries().isEmpty, "joining records nothing")

        var cleanup: [UUID] = []
        do {
            let first = try await addNote(deviceA, fingerprint, "e2e 0238 first")
            cleanup.append(first)
            _ = try await syncA.syncAll()
            _ = try await syncB.pullTeamChanges()
            let entries = await deviceB.fetchUpdateEntries().filter { $0.kind == .teamAnnotations }
            #expect(entries.count == 1)
            #expect(entries.first?.bookServerId == bookB.id.uuidString.lowercased())
            #expect(entries.first?.detail == "\(nameA) highlighted a passage")
            if let row = entries.first { await deviceB.markUpdateRead(id: row.id) }

            // B's phone updates from a build without the mark: cursor kept, mark gone, last
            // sync just before A's next note.
            UserDefaults.standard.removeObject(forKey: markKey)
            let lastSync = Date()
            let second = try await addNote(deviceA, fingerprint, "e2e 0238 second")
            cleanup.append(second)
            _ = try await syncA.syncAll()
            let updatedB = ShpindexInkSyncClient(
                baseURL: server, bearerToken: tokenB, store: deviceB, ownUserId: meB.id, previousSyncAt: lastSync)
            _ = try await updatedB.pullTeamChanges()
            let unread = await deviceB.fetchUpdateEntries().filter { $0.kind == .teamAnnotations && !$0.isRead }
            #expect(unread.map(\.detail) == ["\(nameA) highlighted a passage"], "the note after the update is announced")
        } catch {
            await removeAll(cleanup, deviceA, syncA)
            throw error
        }
        await removeAll(cleanup, deviceA, syncA)
        UserDefaults.standard.removeObject(forKey: markKey)
        TeamUpdateNoteStore.standard.clearAll()
    }

    // MARK: - Helpers

    private func addNote(_ device: PersistenceActor, _ fingerprint: DocumentFingerprint, _ quote: String) async throws -> UUID {
        let text = "\(quote) \(UUID().uuidString.prefix(8))"
        let locator = Locator(
            bookFingerprint: fingerprint, href: "chapter1.xhtml", progression: 0.5, totalProgression: 0.25,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: text, textContextBefore: "before ", textContextAfter: nil)
        return try await device.addHighlight(
            locator: locator, anchor: nil, selectedText: text, color: "yellow", note: "a note",
            toBookWithKey: fingerprint.canonicalKey).highlightId
    }

    private func removeAll(_ ids: [UUID], _ device: PersistenceActor, _ sync: ShpindexInkSyncClient) async {
        for id in ids { try? await device.removeHighlight(highlightId: id) }
        _ = try? await sync.syncAll()
    }

    private func device(
        _ book: ShpindexLibraryBook, _ fingerprint: DocumentFingerprint, account: String
    ) async throws -> PersistenceActor {
        let persistence = PersistenceActor(modelContainer: try PersistenceTestHelper.makeContainer())
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fingerprint.canonicalKey, title: "mini-epub3", author: nil, coverImagePath: nil,
            fingerprint: fingerprint, provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()))
        #expect(try await persistence.prepareInkSyncAccount(account, reset: false))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: account)
        return persistence
    }

    private func get(_ server: URL, _ token: String, _ path: String) async throws -> Data {
        let response = try await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
            method: "GET", url: server.appendingPathComponent(String(path.dropFirst())),
            headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"], body: nil))
        try #require(response.statusCode == 200, "GET \(path) status \(response.statusCode)")
        return response.body
    }

    private func sender(_ server: URL, _ token: String) -> ShpindexBookUpload.Send {
        { method, path, headers, body in
            let base = server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let url = try #require(URL(string: base + path))
            var all = headers
            all["Authorization"] = "Bearer \(token)"
            all["Accept"] = all["Accept"] ?? "application/json"
            if body != nil, all["Content-Type"] == nil { all["Content-Type"] = "application/json" }
            return try await URLSessionShpindexTransport().send(
                ShpindexHTTPRequest(method: method, url: url, headers: all, body: body))
        }
    }
}
