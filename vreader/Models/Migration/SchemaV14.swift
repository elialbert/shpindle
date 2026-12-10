import SwiftData

/// Adds `ShpindexPositionState`, the per-book reading-position sync state (task 92).
/// Every other entity is unchanged from SchemaV13, so V13→V14 is a lightweight stage.
enum SchemaV14: VersionedSchema {
    static let versionIdentifier = Schema.Version(14, 0, 0)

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
            ShpindexPositionState.self,
        ]
    }
}
