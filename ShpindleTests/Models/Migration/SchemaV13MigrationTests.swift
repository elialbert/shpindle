import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Schema V12 to V13 migration")
struct SchemaV13MigrationTests {
    private let added = Date(timeIntervalSince1970: 1_700_000_000)
    private let updated = Date(timeIntervalSince1970: 1_700_000_090)
    private let bytes = Data([1, 3, 5])
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "b", count: 64), fileByteCount: 8192, format: .epub
    )

    @Test func diskStorePreservesEveryKeptEntity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))
        let before = try seedV12(configuration)

        let container = try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV13.models), configuration: configuration
        )
        let after = try snapshot(ModelContext(container))

        #expect(Set(container.schema.entities.map(\.name)) == Set(before.keys))
        for name in before.keys.sorted() {
            #expect(after[name] == before[name], "Persisted fields changed for \(name)")
        }
    }

    private func seedV12(_ configuration: ModelConfiguration) throws -> [String: Set<[AnyHashable]>] {
        let context = ModelContext(try ModelContainer(
            for: Schema(SchemaV12.models), configurations: [configuration]
        ))
        let key = fingerprint.canonicalKey
        let locator = Locator(
            bookFingerprint: fingerprint, href: "chapter.xhtml", progression: 0.25, totalProgression: 0.5,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "quote", textContextBefore: "before", textContextAfter: "after"
        )
        let provenance = ImportProvenance(
            source: .filesApp, importedAt: added, originalURLBookmarkData: bytes,
            convertedFromKindleExtension: "mobi", converterVersion: 3
        )
        let book = SchemaV11.Book(
            fingerprint: fingerprint, title: "Book", author: "Author", coverImagePath: "cover.jpg",
            provenance: provenance, addedAt: added, isFavorite: true, tags: ["tag"],
            originalExtension: "mobi", sourceCanonicalKey: "azw3:source:2048"
        )
        book.lastOpenedAt = updated
        book.fileState = "remoteOnly"
        book.seriesName = "Series"
        book.seriesIndex = 2
        book.totalPageCount = 12
        book.totalWordCount = 3600
        book.totalTextLengthUTF16 = 20000
        book.detectedEncoding = "utf-8"
        book.blobPath = "old-backup.epub"
        let shelf = SchemaV11.BookCollection(name: "Retired shelf", createdAt: added)
        context.insert(book)
        context.insert(shelf)
        shelf.books.append(book)

        let position = SchemaV11.ReadingPosition(locator: locator, updatedAt: updated, deviceId: "device")
        position.vreaderLocatorData = bytes
        book.readingPosition = position
        let bookmark = SchemaV11.Bookmark(locator: locator, title: "Bookmark", createdAt: added)
        bookmark.updatedAt = updated
        book.bookmarks.append(bookmark)
        let highlight = SchemaV11.Highlight(
            locator: locator, selectedText: "selection", color: "green", note: "note", createdAt: added
        )
        highlight.anchorData = bytes
        highlight.updatedAt = updated
        book.highlights.append(highlight)
        let note = SchemaV11.AnnotationNote(locator: locator, content: "note contents", createdAt: added)
        note.updatedAt = updated
        book.annotations.append(note)

        let inkId = UUID()
        let inkFlags = [inkId: false, UUID(): true]
        for (id, deleted) in inkFlags {
            context.insert(SchemaV12.InkAnnotation(
                annotationId: id, bookId: "book-id", bookFingerprintKey: key, fileSha256: "hash",
                locatorData: bytes, color: "blue", opacity: 0.4, width: 0.06,
                strokesData: bytes, layoutData: bytes, clientData: bytes, rev: 18,
                serverBaselineRev: 17, serverBaselineDeleted: !deleted, hasSynced: true,
                syncedTenantId: "tenant", deleted: deleted, clientCreatedAt: added,
                createdAt: added, updatedAt: updated
            ))
        }
        context.insert(TeammateInkAnnotation(
            userId: "teammate", annotationId: inkId, bookId: "book-id", bookFingerprintKey: key,
            fileSha256: "hash", locatorData: bytes, color: "yellow", opacity: 0.3, width: 0.08,
            strokesData: bytes, layoutData: bytes, rev: 20,
            clientCreatedAt: added, createdAt: added, updatedAt: updated
        ))
        context.insert(InkSyncOutboxEntry(
            annotationId: inkId, bookId: "book-id", bookFingerprintKey: key, fileSha256: "hash",
            action: "upsert", baseRev: 19, payloadData: bytes, createdAt: updated, sequence: 7
        ))
        context.insert(ShpindexSyncedBook(
            bookId: "book-id", fingerprintKey: key, fileSha256: "hash", rev: 19, removed: true, purged: true
        ))
        context.insert(InkSyncState(
            stateKey: "state", syncCursor: "cursor", syncEpoch: "epoch", tenantId: "tenant",
            teamCursor: "team-cursor", headRev: 20, teamHeadRev: 21
        ))
        try context.save()
        let result = try snapshot(context, legacyInkFlags: inkFlags)
        #expect(result.values.map(\.count).sorted() == Array(repeating: 1, count: 9) + [2])
        return result
    }

    private func snapshot(
        _ context: ModelContext, legacyInkFlags: [UUID: Bool]? = nil
    ) throws -> [String: Set<[AnyHashable]>] {
        func rows<Model: PersistentModel>(
            _ type: Model.Type, _ fields: (Model) throws -> [AnyHashable]
        ) throws -> Set<[AnyHashable]> {
            Set(try context.fetch(FetchDescriptor<Model>()).map(fields))
        }

        var result: [String: Set<[AnyHashable]>] = [
            "TeammateInkAnnotation": try rows(TeammateInkAnnotation.self) {
                [$0.compositeKey, $0.userId, $0.annotationId, $0.bookId, AnyHashable($0.bookFingerprintKey),
                 AnyHashable($0.fileSha256), $0.locatorData, $0.color, $0.opacity, $0.width, $0.strokesData,
                 $0.layoutData, $0.rev, AnyHashable($0.clientCreatedAt), AnyHashable($0.createdAt),
                 AnyHashable($0.updatedAt)]
            },
            "InkSyncOutboxEntry": try rows(InkSyncOutboxEntry.self) {
                [$0.opId, $0.annotationId, AnyHashable($0.bookId), $0.bookFingerprintKey, AnyHashable($0.fileSha256),
                 $0.action, $0.baseRev, AnyHashable($0.payloadData), $0.createdAt, $0.sequence]
            },
            "ShpindexSyncedBook": try rows(ShpindexSyncedBook.self) {
                [$0.bookId, AnyHashable($0.fingerprintKey), AnyHashable($0.fileSha256), $0.rev, $0.removed, $0.purged]
            },
            "InkSyncState": try rows(InkSyncState.self) {
                [$0.stateKey, AnyHashable($0.syncCursor), AnyHashable($0.syncEpoch), AnyHashable($0.tenantId),
                 AnyHashable($0.teamCursor), $0.headRev, $0.teamHeadRev]
            },
        ]
        if let legacyInkFlags {
            result["Book"] = try rows(SchemaV11.Book.self) {
                [$0.fingerprintKey, $0.fingerprint, $0.title, AnyHashable($0.author),
                 AnyHashable($0.coverImagePath), $0.format, $0.fileByteCount, AnyHashable($0.sourceCanonicalKey),
                 $0.fileState, $0.provenance, $0.addedAt, AnyHashable($0.lastOpenedAt), $0.isFavorite, $0.tags,
                 AnyHashable($0.seriesName), AnyHashable($0.seriesIndex), AnyHashable($0.totalPageCount),
                 AnyHashable($0.readingPosition?.locator), Set($0.bookmarks.map(\.bookmarkId)),
                 Set($0.highlights.map(\.highlightId)), Set($0.annotations.map(\.annotationId))]
            }
            result["ReadingPosition"] = try rows(SchemaV11.ReadingPosition.self) {
                [$0.locator, AnyHashable($0.vreaderLocatorData), $0.updatedAt, $0.deviceId,
                 AnyHashable($0.book?.fingerprintKey)]
            }
            result["Bookmark"] = try rows(SchemaV11.Bookmark.self) {
                [$0.bookmarkId, $0.profileKey, $0.locator, AnyHashable($0.title), $0.createdAt, $0.updatedAt,
                 AnyHashable($0.book?.fingerprintKey)]
            }
            result["Highlight"] = try rows(SchemaV11.Highlight.self) {
                [$0.highlightId, $0.profileKey, $0.locator, AnyHashable($0.anchorData), $0.selectedText, $0.color,
                 AnyHashable($0.note), $0.createdAt, $0.updatedAt, AnyHashable($0.book?.fingerprintKey)]
            }
            result["AnnotationNote"] = try rows(SchemaV11.AnnotationNote.self) {
                [$0.annotationId, $0.profileKey, $0.locator, $0.content, $0.createdAt, $0.updatedAt,
                 AnyHashable($0.book?.fingerprintKey)]
            }
            result["InkAnnotation"] = try rows(SchemaV12.InkAnnotation.self) {
                // The V12 accessor collides with Core Data's deletion flag on iOS 26.
                let deleted = try #require(legacyInkFlags[$0.annotationId])
                return [$0.annotationId, $0.bookId, $0.bookFingerprintKey, AnyHashable($0.fileSha256), $0.locatorData,
                 $0.color, $0.opacity, $0.width, $0.strokesData, $0.layoutData, AnyHashable($0.clientData), $0.rev,
                 $0.serverBaselineRev, $0.serverBaselineDeleted, $0.hasSynced, AnyHashable($0.syncedTenantId),
                 $0.clientCreatedAt, $0.createdAt, $0.updatedAt, deleted]
            }
        } else {
            result["Book"] = try rows(Book.self) {
                [$0.fingerprintKey, $0.fingerprint, $0.title, AnyHashable($0.author),
                 AnyHashable($0.coverImagePath), $0.format, $0.fileByteCount, AnyHashable($0.sourceCanonicalKey),
                 $0.fileState, $0.provenance, $0.addedAt, AnyHashable($0.lastOpenedAt), $0.isFavorite, $0.tags,
                 AnyHashable($0.seriesName), AnyHashable($0.seriesIndex), AnyHashable($0.totalPageCount),
                 AnyHashable($0.readingPosition?.locator), Set($0.bookmarks.map(\.bookmarkId)),
                 Set($0.highlights.map(\.highlightId)), Set($0.annotations.map(\.annotationId))]
            }
            result["ReadingPosition"] = try rows(ReadingPosition.self) {
                [$0.locator, AnyHashable($0.vreaderLocatorData), $0.updatedAt, $0.deviceId,
                 AnyHashable($0.book?.fingerprintKey)]
            }
            result["Bookmark"] = try rows(Bookmark.self) {
                [$0.bookmarkId, $0.profileKey, $0.locator, AnyHashable($0.title), $0.createdAt, $0.updatedAt,
                 AnyHashable($0.book?.fingerprintKey)]
            }
            result["Highlight"] = try rows(Highlight.self) {
                [$0.highlightId, $0.profileKey, $0.locator, AnyHashable($0.anchorData), $0.selectedText, $0.color,
                 AnyHashable($0.note), $0.createdAt, $0.updatedAt, AnyHashable($0.book?.fingerprintKey)]
            }
            result["AnnotationNote"] = try rows(AnnotationNote.self) {
                [$0.annotationId, $0.profileKey, $0.locator, $0.content, $0.createdAt, $0.updatedAt,
                 AnyHashable($0.book?.fingerprintKey)]
            }
            result["InkAnnotation"] = try rows(InkAnnotation.self) {
                [$0.annotationId, $0.bookId, $0.bookFingerprintKey, AnyHashable($0.fileSha256), $0.locatorData,
                 $0.color, $0.opacity, $0.width, $0.strokesData, $0.layoutData, AnyHashable($0.clientData), $0.rev,
                 $0.serverBaselineRev, $0.serverBaselineDeleted, $0.hasSynced, AnyHashable($0.syncedTenantId),
                 $0.clientCreatedAt, $0.createdAt, $0.updatedAt, $0.tombstoned]
            }
        }
        return result
    }
}
