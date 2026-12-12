// Purpose: Schema version 4 — adds BookSource and ContentReplacementRule models.
//
// Changes from V3:
// - New BookSource @Model (web novel source definitions).
// - New ContentReplacementRule @Model (text replacement rules).
// - Both are independent entities — no relationship changes to existing models.
// - All new fields are optional/defaulted, so lightweight migration applies.
//
// @coordinates-with: SchemaV3.swift, BookSource.swift, ContentReplacementRule.swift

import Foundation
import SwiftData

/// Schema version 4: adds BookSource and ContentReplacementRule entities.
enum SchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)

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
