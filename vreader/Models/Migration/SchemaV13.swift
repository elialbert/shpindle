import SwiftData

/// Removes retired persistence and renames the ink tombstone attribute.
enum SchemaV13: VersionedSchema {
    static let versionIdentifier = Schema.Version(13, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            Book.self,
            ReadingPosition.self,
            Bookmark.self,
            Highlight.self,
            AnnotationNote.self,
            InkAnnotation.self,
            TeammateInkAnnotation.self,
            InkSyncOutboxEntry.self,
            ShpindexSyncedBook.self,
            InkSyncState.self,
        ]
    }
}
