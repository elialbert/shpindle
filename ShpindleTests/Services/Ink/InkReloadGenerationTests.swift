// Purpose: Regression test for PR #31 review P2-1 (task 0026). The open-time
// ink load survives its caller's cancellation, so it can finish after a newer
// reload (a sync pull) and overwrite that reload's fresher annotations. Only the
// most recently started load may publish its result.

import Foundation
import Testing
@testable import Shpindle

/// `InkPersisting` stub whose first live-ink fetch suspends until released,
/// and whose fetches return a scripted answer per call.
private actor GatedLoadStore: InkPersisting {
    private let answers: [[InkAnnotationRecord]]
    private var fetchCount = 0
    private var entered: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    init(answers: [[InkAnnotationRecord]]) { self.answers = answers }

    func waitUntilFirstFetchSuspended() async {
        if release != nil { return }
        await withCheckedContinuation { entered = $0 }
    }

    func releaseFirstFetch() {
        release?.resume()
        release = nil
    }

    func fetchLiveInkAnnotations(bookFingerprintKey: String, bookId: String?, fileSha256: String?) async throws -> [InkAnnotationRecord] {
        fetchCount += 1
        let call = fetchCount
        if call == 1 {
            await withCheckedContinuation { cont in
                release = cont
                entered?.resume()
                entered = nil
            }
        }
        return answers[min(call, answers.count) - 1]
    }

    func saveLocalInkUpsert(_ record: InkAnnotationRecord) async throws -> InkOutboxOpRecord {
        throw CancellationError()
    }
    func saveLocalInkDelete(annotationId: UUID, bookFingerprintKey: String, bookId: String?, fileSha256: String?) async throws -> InkOutboxOpRecord? { nil }
    func fetchAllInkAnnotations(includeDeleted: Bool) async throws -> [InkAnnotationRecord] { [] }
    func fetchInkAnnotation(id: UUID) async throws -> InkAnnotationRecord? { nil }
    func fetchTeammateInkAnnotations(bookFingerprintKey: String?, bookId: String?, fileSha256: String?) async throws -> [TeammateInkAnnotationRecord] { [] }
    func fetchAllTeammateInkAnnotations() async throws -> [TeammateInkAnnotationRecord] { [] }
    func fetchPendingInkOutboxOps() async throws -> [InkOutboxOpRecord] { [] }
    func fetchInkSyncState() async throws -> InkSyncCursorState {
        InkSyncCursorState(syncCursor: nil, syncEpoch: nil, tenantId: nil, teamCursor: nil, headRev: 0, teamHeadRev: 0)
    }
    func fetchSyncedBooks() async throws -> [ShpindexBookRecord] { [] }
    func upsertSyncedBooks(_ books: [ShpindexBookRecord]) async throws {}
    func applyPushApplied(opId: UUID, annotationId: UUID, newRev: Int64, resolvedBookId: String?) async throws {}
    func applyPushAdoptEntity(opId: UUID, entity: InkAnnotationRecord) async throws {}
    func applyPushGone(opId: UUID, annotationId: UUID) async throws {}
    func clearRejectedOutboxOp(opId: UUID) async throws {}
    func applyIncrementalSyncPull(_ batch: InkPullChangeBatch) async throws {}
    func applyIncrementalTeamPull(_ batch: TeamInkChangeBatch) async throws {}
    func replaceTeammateInkSnapshot(records: [TeammateInkAnnotationRecord], cursor: String, headRev: Int64) async throws {}
    func applyPrunedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyTenantChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyTenantAndEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
}

@Suite("Ink reload generations (task 0026, PR #31 review P2-1)")
@MainActor
struct InkReloadGenerationTests {

    private let key = "epub:aaa:100"

    private func record() throws -> InkAnnotationRecord {
        let date = Date(timeIntervalSince1970: 1_765_044_600)
        return InkAnnotationRecord(
            id: UUID(), bookId: "book-1", bookFingerprintKey: key, fileSha256: "aaa",
            locator: try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.1),
            color: "#FF0000", opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [1000, 1000, 2000, 1000])],
            layout: try InkLayout(aspectRatio: 0.6, fontSize: 18.0),
            clientData: nil, rev: 1, deleted: false,
            clientCreatedAt: date, createdAt: date, updatedAt: date
        )
    }

    @Test("A stale open-time load finishing last does not overwrite a newer reload")
    func staleOpenLoadDoesNotOverwriteNewerReload() async throws {
        // The open-time load reads the store before a sync pull deletes the
        // record; the sync reload reads it after.
        let store = GatedLoadStore(answers: [[try record()], []])
        let session = InkDrawingSession(store: store)
        let key = key
        let openLoad = Task { @MainActor in
            try await session.loadAnnotationsForOpenBook(bookFingerprintKey: key, bookId: nil, fileSha256: "aaa")
        }
        await store.waitUntilFirstFetchSuspended()

        try await session.loadAnnotations(bookFingerprintKey: key, bookId: nil, fileSha256: "aaa")
        #expect(session.ownAnnotations.isEmpty)

        await store.releaseFirstFetch()
        try await openLoad.value
        #expect(session.ownAnnotations.isEmpty)
    }

    @Test("A load that is not superseded still publishes its result")
    func soleLoadPublishes() async throws {
        let store = GatedLoadStore(answers: [[try record()]])
        let session = InkDrawingSession(store: store)
        let key = key
        let load = Task { @MainActor in
            try await session.loadAnnotations(bookFingerprintKey: key, bookId: nil, fileSha256: "aaa")
        }
        await store.waitUntilFirstFetchSuspended()
        await store.releaseFirstFetch()
        try await load.value
        #expect(session.ownAnnotations.count == 1)
    }
}
