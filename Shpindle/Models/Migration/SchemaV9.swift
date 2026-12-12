// Purpose: Schema version 9 — adds the additive `ChatSession` @Model entity plus
// the new to-many `Book.chatSessions` cascade relationship (Feature #88, WI-1).
// The migration is lightweight because it is purely additive (a new entity + a
// new to-many relationship, no field changes to existing models); SwiftData's
// implicit lightweight migration applies and no explicit MigrationStage is
// required. The model SET is V8's set plus `ChatSession`.
//
// @coordinates-with: SchemaV8.swift, ChatSession.swift, Book.swift,
//   dev-docs/plans/20260605-feature-88-conversation-sessions.md (WI-1)

import Foundation
import SwiftData

/// Schema version 9: adds the additive `ChatSession` entity for multiple
/// switchable, persisted AI conversations per book.
enum SchemaV9: VersionedSchema {
    static let versionIdentifier = Schema.Version(9, 0, 0)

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
            SchemaV10.ChatSession.self,
        ]
    }
}
