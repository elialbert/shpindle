import SwiftData

/// Adds `ShpindexAnnotationState` and `ShpindexAnnotationBackfill`, the highlight,
/// note and bookmark sync state (task 0095). Every other entity is unchanged from
/// SchemaV14, so V14→V15 is a lightweight stage.
enum SchemaV15: VersionedSchema {
    static let versionIdentifier = Schema.Version(15, 0, 0)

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
            ShpindexAnnotationState.self,
            ShpindexAnnotationBackfill.self,
        ]
    }
}
