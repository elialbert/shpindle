// Purpose: Schema version 1 baseline for SwiftData migration support.
// Every schema change requires a new version, migration plan, fixture, and rollback behavior.
//
// Key decisions:
// - SwiftData cannot enforce @Attribute(.unique) on a Codable struct (stored as an
//   opaque blob), so unique keys are primitive columns (String, UUID) derived from it:
//   - Book.fingerprintKey: "{format}:{sha256}:{byteCount}"
//   - ReadingSession.sessionId, ReadingStats.bookFingerprintKey
//   - Bookmark/Highlight/AnnotationNote.profileKey: "{bookKey}:{locatorHash}"
// - Cover images are stored as file paths (coverImagePath) to avoid inline blobs.

import Foundation
import SwiftData

/// Schema version 1: baseline schema for Shpindle.
/// All models defined in this version.
enum SchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            SchemaV10.Book.self,
            SchemaV10.ReadingPosition.self,
            SchemaV10.Bookmark.self,
            SchemaV10.Highlight.self,
            SchemaV10.AnnotationNote.self,
            SchemaV10.ReadingSession.self,
            SchemaV10.ReadingStats.self,
        ]
    }
}

/// Migration plan for Shpindle schema evolution.
/// Schemas listed oldest-to-newest; stages define how to migrate between them.
///
/// NOTE: SchemaV1–V10 reference the FROZEN pre-0009 model types
/// (`SchemaV10.Book` etc., see `Legacy/`), which is what they all resolved to
/// before task 0009 removed the AI models. V11 and V12 use frozen
/// library types, and V12 keeps the original ink annotation shape.
enum ShpindleMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self, SchemaV7.self, SchemaV8.self, SchemaV9.self, SchemaV10.self, SchemaV11.self, SchemaV12.self, SchemaV13.self, SchemaV14.self, SchemaV15.self, SchemaV16.self, SchemaV17.self, SchemaV18.self]
    }

    static var stages: [MigrationStage] {
        // V10→V11 (task 0009) drops the AI entities (`ChapterTranslation`,
        // `ChatSession`) and `Book.chatSessions`. Once a plan carries any
        // explicit stage, Core Data's staged migration manager requires every
        // subsequent schema version to be connected by a stage, so V11→V12
        // (task 0023, additive ink entities) is an explicit lightweight stage.
        [
            .lightweight(fromVersion: SchemaV10.self, toVersion: SchemaV11.self),
            .lightweight(fromVersion: SchemaV11.self, toVersion: SchemaV12.self),
            .lightweight(fromVersion: SchemaV12.self, toVersion: SchemaV13.self),
            .lightweight(fromVersion: SchemaV13.self, toVersion: SchemaV14.self),
            .lightweight(fromVersion: SchemaV14.self, toVersion: SchemaV15.self),
            .lightweight(fromVersion: SchemaV15.self, toVersion: SchemaV16.self),
            .lightweight(fromVersion: SchemaV16.self, toVersion: SchemaV17.self),
            .lightweight(fromVersion: SchemaV17.self, toVersion: SchemaV18.self),
        ]
    }
}
