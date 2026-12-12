// Purpose: SwiftUI Environment injection for the live BookImporter so screens
// such as the Shpindex library can import without threading the reference
// through every parent view.
//
// @coordinates-with: ShpindleApp.swift, ShpindexLibraryEntry.swift,
//   PersistenceActorEnvironment.swift, BookImporting.swift

import SwiftUI

private struct BookImporterKey: EnvironmentKey {
    static let defaultValue: (any BookImporting)? = nil
}

extension EnvironmentValues {
    /// The live BookImporter for this app launch. Nil in previews and tests
    /// that don't inject one — consumers should treat it as optional.
    var bookImporter: (any BookImporting)? {
        get { self[BookImporterKey.self] }
        set { self[BookImporterKey.self] = newValue }
    }
}
