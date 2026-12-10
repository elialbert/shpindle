// Purpose: Schema version 5 — adds Book.originalExtension to support feature #46
// (remote backup restore, since removed). Optional String field defaults to nil for legacy
// rows; lightweight migration applies automatically because the field is additive.
//
// @coordinates-with: SchemaV4.swift, Book.swift,
//   (originalExtension supported the removed backup restore; plan removed in #112; see git history)

import Foundation
import SwiftData

/// Schema version 5: adds Book.originalExtension for backup blob extension preservation.
enum SchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            SchemaV10.Book.self,
            SchemaV10.ReadingPosition.self,
            SchemaV10.Bookmark.self,
            SchemaV10.Highlight.self,
            SchemaV10.AnnotationNote.self,
            SchemaV10.ReadingSession.self,
            SchemaV10.ReadingStats.self,
            SchemaV10.BookCollection.self,
            SchemaV10.BookSource.self,
            SchemaV10.ContentReplacementRule.self,
        ]
    }
}
