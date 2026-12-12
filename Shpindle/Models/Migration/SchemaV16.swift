import SwiftData

/// Adds `ShpindexPositionOffer`, the §16.6 position offer kept when another device's
/// position cannot be adopted (task 0101). Every other entity is unchanged from
/// SchemaV15, so V15→V16 is a lightweight stage.
enum SchemaV16: VersionedSchema {
    static let versionIdentifier = Schema.Version(16, 0, 0)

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
            ShpindexPositionOffer.self,
        ]
    }
}
