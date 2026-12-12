// Purpose: Schema version 12 — task 0023 adds translucent highlighter ink
// annotation persistence (`InkAnnotation`, `TeammateInkAnnotation`,
// `InkSyncOutboxEntry`, `ShpindexSyncedBook`, `InkSyncState`).
//
// Migration: V11 → V12 is purely additive (new entities only; no existing
// model changed), handled by SwiftData's lightweight migration.
//
// @coordinates-with: SchemaV11.swift, SchemaV1.swift (ShpindleMigrationPlan),
//   InkAnnotation.swift, ShpindleApp.swift

import Foundation
import SwiftData

/// Schema version 12: adds ink annotations, teammate ink cache, and ink sync state.
enum SchemaV12: VersionedSchema {
    static let versionIdentifier = Schema.Version(12, 0, 0)

    static var models: [any PersistentModel.Type] {
        SchemaV11.models + [
            SchemaV12.InkAnnotation.self,
            TeammateInkAnnotation.self,
            InkSyncOutboxEntry.self,
            ShpindexSyncedBook.self,
            InkSyncState.self,
        ]
    }
}
