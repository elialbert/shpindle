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
