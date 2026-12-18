// Purpose: DEBUG-only seed for the update center (task 0219). With `--seed-update-center`,
// fills the inbox with sample entries across three days so UI tests can drive the list,
// the badge, "Mark all read" and the missing-book alert without a server.
//
// @coordinates-with: ShpindleApp.swift, UpdateEntry.swift, UpdateCenterView.swift

#if DEBUG

import Foundation
import SwiftData

extension TestSeeder {
    static let updateCenterArgument = "--seed-update-center"

    static func seedUpdateCenter(persistence: PersistenceActor) async {
        await persistence.debugSeedUpdateEntries()
    }
}

extension PersistenceActor {
    /// Links to the first local book (if any) so one row opens a book; the rest point nowhere.
    func debugSeedUpdateEntries() {
        let context = ModelContext(modelContainer)
        let firstKey = (try? context.fetch(FetchDescriptor<Book>()))?.first?.fingerprintKey
        let firstTitle = (try? context.fetch(FetchDescriptor<Book>()))?.first?.title ?? "The Witch"
        let now = Date()
        let rows: [(UpdateEntryKind, String?, String, String, TimeInterval)] = [
            (.syncProblem, nil, "Sync problem", "3 changes waiting, server unreachable", 600),
            (.teamAnnotations, firstKey, firstTitle, "Sara added 3 notes", 1_800),
            (.positionMoved, firstKey, firstTitle, "Position updated from Web", 3_600),
            (.sharedBook, firstKey, firstTitle, "New book in the shared library", 7_200),
            (.sharedBook, "debug-missing-fingerprint", "A book that was deleted",
             "New book in the shared library", 90_000),
            (.highlightsMoved, nil, "Old highlights", "Highlights updated from iPad", 200_000),
        ]
        for (kind, key, title, detail, age) in rows {
            context.insert(UpdateEntry(
                kind: kind, bookServerId: key == nil ? nil : "debug-\(title)", fingerprintKey: key,
                title: title, detail: detail, createdAt: now.addingTimeInterval(-age)
            ))
        }
        try? context.save()
        NotificationCenter.default.post(name: .updateCenterDidChange, object: nil)
    }
}

#endif
