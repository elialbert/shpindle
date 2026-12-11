// Purpose: Pull and snapshot pages apply ink upserts and teammate ink rows with a
// constant number of fetches per batch, not one per row (task 0142), and the
// batched path keeps the per-row results. Timings are printed as "PERF 0142".

import Foundation
import SwiftData
import Testing
@testable import vreader

@Suite("Ink pull batches fetch once per batch (task 0142)")
struct ShpindexInkPullBatchTests {

    private let bookId = "book-0142"
    private let fingerprintKey = "epub:sha0142:2048"
    private let sha = "sha0142"
    private let created = Date(timeIntervalSince1970: 1_765_044_600)

    // MARK: - Fixtures

    private func makePersistence() throws -> PersistenceActor {
        PersistenceActor(modelContainer: try ModelContainer(
            for: Schema(SchemaV16.models),
            configurations: [ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)]
        ))
    }

    private func ink(_ id: UUID, rev: Int64, color: String = "yellow", fingerprint: String? = nil) throws -> InkAnnotationRecord {
        InkAnnotationRecord(
            id: id, bookId: bookId, bookFingerprintKey: fingerprint ?? fingerprintKey, fileSha256: sha,
            locator: try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch01.xhtml", progression: 0.4),
            color: color, opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [100, 100, 200, 200])],
            layout: try InkLayout(aspectRatio: 0.65, fontSize: 18), clientData: nil,
            rev: rev, deleted: false, clientCreatedAt: created, createdAt: created, updatedAt: created
        )
    }

    private func teammate(_ id: UUID, user: String = "mate", rev: Int64, color: String = "pink") throws -> TeammateInkAnnotationRecord {
        TeammateInkAnnotationRecord(
            userId: user, annotationId: id, bookId: bookId, bookFingerprintKey: nil, fileSha256: sha,
            locator: try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch01.xhtml", progression: 0.4),
            color: color, opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [10, 10])],
            layout: try InkLayout(aspectRatio: 0.65, fontSize: 18),
            rev: rev, clientCreatedAt: nil, createdAt: nil, updatedAt: nil
        )
    }

    private func book() -> ShpindexBookRecord {
        ShpindexBookRecord(
            bookId: bookId, fingerprintKey: fingerprintKey, fileSha256: sha,
            rev: 1, removed: false, purged: false
        )
    }

    private func page(_ inks: [InkAnnotationRecord], headRev: Int64) -> InkPullChangeBatch {
        InkPullChangeBatch(
            books: [book()], inkUpserts: inks, annotationTombstones: [],
            cursor: "i:ep1:t1:\(headRev)", epoch: "ep1", tenantId: "t1", headRev: headRev
        )
    }

    private func seconds(_ work: () async throws -> Void) async rethrows -> Double {
        let clock = ContinuousClock()
        let elapsed = try await clock.measure { try await work() }
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// Fetches the ink pull path issued while `work` ran.
    private func countingFetches(_ work: () async throws -> Void) async rethrows -> Int {
        let counter = InkFetchCounter()
        try await InkPullLookup.$fetchCounter.withValue(counter) { try await work() }
        return counter.value
    }

    // MARK: - Fetch counts

    @Test("An ink pull page costs the same fetches for 5 rows as for 300 (new and existing rows)")
    func incrementalInkPageFetchCountIsConstant() async throws {
        // bookFingerprintKey "" makes every row resolve its book from the synced books.
        func rows(_ ids: [UUID], rev: Int64) throws -> [InkAnnotationRecord] {
            try ids.map { try ink($0, rev: rev, fingerprint: "") }
        }
        let small = try makePersistence()
        let big = try makePersistence()
        let smallIds = (0..<5).map { _ in UUID() }
        let bigIds = (0..<300).map { _ in UUID() }
        let smallNew = try await countingFetches { try await small.applyIncrementalSyncPull(page(try rows(smallIds, rev: 1), headRev: 1)) }
        let bigNew = try await countingFetches { try await big.applyIncrementalSyncPull(page(try rows(bigIds, rev: 1), headRev: 1)) }
        let smallUpdate = try await countingFetches { try await small.applyIncrementalSyncPull(page(try rows(smallIds, rev: 2), headRev: 2)) }
        let bigUpdate = try await countingFetches { try await big.applyIncrementalSyncPull(page(try rows(bigIds, rev: 2), headRev: 2)) }
        #expect(smallNew == bigNew)
        #expect(smallUpdate == bigUpdate)
        #expect(bigUpdate <= 2) // one for the rows, one for the synced books
        let stored = try await big.fetchAllInkAnnotations()
        #expect(stored.count == 300)
        #expect(stored.allSatisfy { $0.rev == 2 && $0.bookFingerprintKey == fingerprintKey })
    }

    @Test("Every snapshot resync applies its ink page in a constant number of fetches")
    func snapshotInkPageFetchCountIsConstant() async throws {
        func counts(_ n: Int) async throws -> [Int] {
            let p = try makePersistence()
            let ids = (0..<n).map { _ in UUID() }
            try await p.applyIncrementalSyncPull(page(try ids.map { try ink($0, rev: 1) }, headRev: 1))
            let next = { (rev: Int64) in page(try ids.map { try ink($0, rev: rev) }, headRev: rev) }
            return [
                try await countingFetches { try await p.applyPrunedSnapshotResync(try next(2)) },
                try await countingFetches { try await p.applyEpochChangedSnapshotResync(try next(3)) },
                try await countingFetches { try await p.applyTenantChangedSnapshotResync(try next(4)) },
                try await countingFetches { try await p.applyTenantAndEpochChangedSnapshotResync(try next(5)) },
            ]
        }
        let small = try await counts(5)
        let big = try await counts(300)
        #expect(small == big)
        #expect(big.allSatisfy { $0 <= 2 })
    }

    @Test("Teammate snapshot and pull pages cost the same fetches for 5 rows as for 300")
    func teammateFetchCountIsConstant() async throws {
        func counts(_ n: Int) async throws -> (snapshot: Int, pull: Int) {
            let p = try makePersistence()
            let records = try (0..<n).map { _ in try teammate(UUID(), rev: 1) }
            let snapshot = try await countingFetches {
                try await p.replaceTeammateInkSnapshot(records: records, cursor: "ti:1", headRev: 1)
            }
            let events = try records.map { TeamInkChangeEvent.upsert(try teammate($0.annotationId, rev: 2)) }
            let pull = try await countingFetches {
                try await p.applyIncrementalTeamPull(TeamInkChangeBatch(events: events, cursor: "ti:2", headRev: 2))
            }
            #expect(try await p.fetchAllTeammateInkAnnotations().count == n)
            return (snapshot, pull)
        }
        let small = try await counts(5)
        let big = try await counts(300)
        #expect(small == big)
        #expect(big.pull <= 2)
    }

    // MARK: - Same results as the per-row path

    @Test("A row repeated in one page updates the row the page just created")
    func repeatedRowInOnePage() async throws {
        let p = try makePersistence()
        let id = UUID()
        try await p.applyIncrementalSyncPull(page([try ink(id, rev: 1), try ink(id, rev: 2, color: "blue")], headRev: 2))
        let rows = try await p.fetchAllInkAnnotations()
        #expect(rows.count == 1)
        #expect(rows.first?.color == "blue")
        #expect(rows.first?.rev == 2)
    }

    @Test("A row with a pending local edit keeps its local value; others take the server's")
    func pendingRowKeepsLocalValue() async throws {
        let p = try makePersistence()
        let pending = UUID()
        let synced = UUID()
        try await p.applyIncrementalSyncPull(page([try ink(pending, rev: 1), try ink(synced, rev: 1)], headRev: 1))
        _ = try await p.saveLocalInkUpsert(try ink(pending, rev: 1, color: "purple"))
        try await p.applyIncrementalSyncPull(page(
            [try ink(pending, rev: 2, color: "blue"), try ink(synced, rev: 2, color: "blue")], headRev: 2
        ))
        let rows = Dictionary(uniqueKeysWithValues: try await p.fetchAllInkAnnotations().map { ($0.id, $0) })
        #expect(rows[pending]?.color == "purple")
        #expect(rows[pending]?.serverBaselineRev == 2)
        #expect(rows[synced]?.color == "blue")
    }

    @Test("Teammate events in one page apply in order: upsert, delete, upsert again, evict")
    func teammateEventsApplyInOrder() async throws {
        let p = try makePersistence()
        let back = UUID()
        let gone = UUID()
        let evicted = UUID()
        try await p.replaceTeammateInkSnapshot(records: [try teammate(gone, rev: 1)], cursor: "ti:1", headRev: 1)
        try await p.applyIncrementalTeamPull(TeamInkChangeBatch(events: [
            .upsert(try teammate(back, rev: 2)),
            .deleteAnnotation(userId: "mate", annotationId: back),
            .deleteAnnotation(userId: "mate", annotationId: gone),
            .upsert(try teammate(back, rev: 3, color: "blue")),
            .upsert(try teammate(evicted, user: "other", rev: 4)),
            .evictMember(userId: "other"),
        ], cursor: "ti:2", headRev: 4))
        let rows = try await p.fetchAllTeammateInkAnnotations()
        #expect(rows.map(\.annotationId) == [back])
        #expect(rows.first?.color == "blue")
        #expect(rows.first?.rev == 3)
    }

    // MARK: - Timing (reported, not asserted)

    @Test("Timing: a 1,000-row ink page over 1,000 existing rows (PERF 0142)")
    func largeInkPageTiming() async throws {
        let p = try makePersistence()
        let ids = (0..<1000).map { _ in UUID() }
        let seed = try await seconds { try await p.applyIncrementalSyncPull(page(try ids.map { try ink($0, rev: 1) }, headRev: 1)) }
        let update = try await seconds {
            try await p.applyIncrementalSyncPull(page(try ids.map { try ink($0, rev: 2, color: "blue") }, headRev: 2))
        }
        let snapshot = try await seconds {
            try await p.applyPrunedSnapshotResync(page(try ids.map { try ink($0, rev: 3, color: "green") }, headRev: 3))
        }
        let mates = try ids.map { try teammate($0, rev: 1) }
        let team = try await seconds {
            try await p.replaceTeammateInkSnapshot(records: mates, cursor: "ti:1", headRev: 1)
        }
        let line = String(format: "PERF 0142 ink 1000 rows: seed %.3fs, update %.3fs, pruned snapshot %.3fs, teammate snapshot %.3fs",
                          seed, update, snapshot, team)
        print(line)
        Attachment.record(line, named: "perf-0142.txt")
        let rows = try await p.fetchAllInkAnnotations()
        #expect(rows.count == 1000)
        #expect(rows.allSatisfy { $0.color == "green" && $0.rev == 3 })
    }
}
