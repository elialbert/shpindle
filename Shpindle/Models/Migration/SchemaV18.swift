import SwiftData

/// Adds `HighlightReplyLink`, a highlight's `reply_to` (task 0227). Every other entity
/// is unchanged from SchemaV17, so V17→V18 is a lightweight stage.
enum SchemaV18: VersionedSchema {
    static let versionIdentifier = Schema.Version(18, 0, 0)

    static var models: [any PersistentModel.Type] {
        SchemaV17.models + [HighlightReplyLink.self]
    }
}
