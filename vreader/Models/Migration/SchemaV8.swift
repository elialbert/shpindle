// Purpose: Schema version 8 — adds an additive optional `vreaderLocatorData:
// Data?` column to ReadingPosition (Feature #42, WI-2), holding the JSON-encoded
// VReaderLocator envelope. The migration is lightweight because the field is a
// purely-additive optional with no backfill of existing rows; SwiftData's
// implicit lightweight migration applies and no explicit MigrationStage is
// required. The model SET is unchanged from V7 (no new @Model entity).
//
// @coordinates-with: SchemaV7.swift, ReadingPosition.swift, VReaderLocator.swift,
//   (Readium locator column for reading positions; plan removed in #112; see git history)

import Foundation
import SwiftData

/// Schema version 8: ReadingPosition gains the additive optional
/// `vreaderLocatorData: Data?` column for the engine-agnostic locator envelope.
enum SchemaV8: VersionedSchema {
    static let versionIdentifier = Schema.Version(8, 0, 0)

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
            SchemaV10.ChapterTranslation.self,
        ]
    }
}
