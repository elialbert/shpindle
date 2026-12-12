// Purpose: Schema version 11 — task 0009 removes every AI feature, so the
// `ChapterTranslation` and `ChatSession` entities and the `Book.chatSessions`
// cascade relationship are dropped. Its library models are frozen in Legacy/SchemaV11+Models.swift.
//
// Migration: V10 → V11 is an explicit LIGHTWEIGHT stage. Dropping whole
// entities plus the to-many relationship that pointed at one of them is a pure
// removal, which Core Data's inferred mapping handles; no row of a surviving
// entity changes. The stored conversations and translations are discarded.
//
// Every earlier schema (V1–V10) points at the FROZEN types in
// `Legacy/SchemaV10+*.swift`, which reproduce the pre-0009 on-disk shape, so a
// store written by any older build still matches a source schema.
//
// @coordinates-with: SchemaV10.swift, Legacy/SchemaV10+Models.swift,
//   Legacy/SchemaV10+AIModels.swift, SchemaV1.swift (ShpindleMigrationPlan),
//   ShpindleApp.swift

import Foundation
import SwiftData

/// Schema version 11: the AI entities and `Book.chatSessions` are gone.
enum SchemaV11: VersionedSchema {
    static let versionIdentifier = Schema.Version(11, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            Book.self,
            ReadingPosition.self,
            Bookmark.self,
            Highlight.self,
            AnnotationNote.self,
            ReadingSession.self,
            ReadingStats.self,
            BookCollection.self,
            BookSource.self,
            ContentReplacementRule.self,
        ]
    }
}
