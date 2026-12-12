// Purpose: Tests for SchemaV6 migration — adds Book.fileState (default "local")
// and Book.blobPath (optional nil). Lightweight additive migration; existing rows
// default to .local with nil blobPath.
//
// @coordinates-with: SchemaV5.swift, SchemaV6.swift, Book.swift,
//   dev-docs/plans/20260503-feature-47-selective-picker-lazy-load.md (WI-1)

import Testing
import Foundation
import SwiftData
@testable import Shpindle

@Suite("V5toV6Migration")
struct V5toV6MigrationTests {

    // MARK: - SchemaV6 structure

    @Test func schemaV6VersionIsSixZeroZero() {
        #expect(SchemaV6.versionIdentifier == Schema.Version(6, 0, 0))
    }

    @Test func schemaV6HasSameModelCountAsV5() {
        // V6 is additive on Book — same model classes registered.
        #expect(SchemaV6.models.count == SchemaV5.models.count)
    }

    @Test func migrationPlanIncludesV6() {
        // V6 is in the plan; SchemaV7 (feature #56) is now the tail.
        let names = ShpindleMigrationPlan.schemas.map { String(describing: $0) }
        #expect(names.contains(String(describing: SchemaV6.self)))
    }

    @Test func migrationPlanLength() {
        // V1…V16, including the schema cleanup.
        #expect(ShpindleMigrationPlan.schemas.count == 16)
    }

    @Test func migrationPlanIncludesFourExplicitStages() {
        // V5→V6 is a lightweight additive migration (default String + optional String).
        // SwiftData infers V5→V6 automatically; explicit lightweight stages are
        // V10→V11 through V15→V16.
        #expect(ShpindleMigrationPlan.stages.count == 6)
    }

    // MARK: - Book defaults under V6

    @Test func newBookDefaultsToLocalFileState() throws {
        let schema = Schema(SchemaV6.models)
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)

        let fp = DocumentFingerprint(
            contentSHA256: String(repeating: "a", count: 64),
            fileByteCount: 1024,
            format: .epub
        )
        let book = SchemaV10.Book(
            fingerprint: fp,
            title: "Test",
            provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil)
        )
        context.insert(book)
        try context.save()

        // Default fileState is "local"; default blobPath is nil.
        #expect(book.fileState == "local")
        #expect(book.blobPath == nil)
    }

    @Test func bookCanStoreNonLocalFileState() throws {
        let schema = Schema(SchemaV6.models)
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)

        let fp = DocumentFingerprint(
            contentSHA256: String(repeating: "b", count: 64),
            fileByteCount: 2048,
            format: .epub
        )
        let book = SchemaV10.Book(
            fingerprint: fp,
            title: "Remote",
            provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil)
        )
        book.fileState = "remoteOnly"
        book.blobPath = "Shpindle/books/epub/abc_2048.epub"
        context.insert(book)
        try context.save()

        #expect(book.fileState == "remoteOnly")
        #expect(book.blobPath == "Shpindle/books/epub/abc_2048.epub")
    }

    @Test func fetchedBookRetainsFileState() throws {
        let schema = Schema(SchemaV6.models)
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)

        let fp = DocumentFingerprint(
            contentSHA256: String(repeating: "c", count: 64),
            fileByteCount: 4096,
            format: .pdf
        )
        let book = SchemaV10.Book(
            fingerprint: fp,
            title: "Round-trip",
            provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil)
        )
        book.fileState = "downloading"
        book.blobPath = "Shpindle/books/pdf/c_4096.pdf"
        context.insert(book)
        try context.save()

        let key = book.fingerprintKey
        let predicate = #Predicate<SchemaV10.Book> { $0.fingerprintKey == key }
        let descriptor = FetchDescriptor<SchemaV10.Book>(predicate: predicate)
        let fetched = try context.fetch(descriptor).first
        #expect(fetched != nil)
        #expect(fetched?.fileState == "downloading")
        #expect(fetched?.blobPath == "Shpindle/books/pdf/c_4096.pdf")
    }
}
