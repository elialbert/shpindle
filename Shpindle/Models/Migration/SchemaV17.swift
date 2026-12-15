import SwiftData

/// Adds `UpdateEntry`, the in-app update center's list (task 0219). Every other entity is
/// unchanged from SchemaV16, so V16→V17 is a lightweight stage.
enum SchemaV17: VersionedSchema {
    static let versionIdentifier = Schema.Version(17, 0, 0)

    static var models: [any PersistentModel.Type] {
        SchemaV16.models + [UpdateEntry.self]
    }
}
