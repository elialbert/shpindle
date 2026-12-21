// Purpose: One row of the in-app update center (task 0219): something the app learned during
// sync that the reader may want to see (a new shared book, a position or highlights that moved
// from another device, or a sync problem). In-app only; no iOS notifications.
//
// Key decisions:
// - The title is copied when the entry is made, so the row still reads right after the book
//   is deleted. `fingerprintKey` only decides whether a tap can open a book.
// - `bookServerId` + `kind` is the dedupe subject (see PersistenceActor+UpdateCenter).
//
// @coordinates-with: PersistenceActor+UpdateCenter.swift, SchemaV17.swift

import Foundation
import SwiftData

enum UpdateEntryKind: String, Sendable, CaseIterable {
    case sharedBook
    case positionMoved
    case highlightsMoved
    case syncProblem
    /// Task 0236: teammates added highlights or notes to a book on this device.
    case teamAnnotations

    var category: UpdateCategory {
        switch self {
        case .sharedBook: .sharedBooks
        case .positionMoved, .highlightsMoved: .myDevices
        case .syncProblem: .syncProblems
        case .teamAnnotations: .teammates
        }
    }
}

/// What a Settings toggle switches on or off.
enum UpdateCategory: String, Sendable, CaseIterable {
    case sharedBooks, myDevices, syncProblems, teammates

    var defaultsKey: String { "updateCenter.\(rawValue)" }

    func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }
}

@Model
final class UpdateEntry {
    @Attribute(.unique) var entryId: UUID
    var kind: String
    /// Server book id; nil for a sync problem.
    var bookServerId: String?
    var fingerprintKey: String?
    var title: String
    var detail: String
    var createdAt: Date
    var readAt: Date?

    init(
        entryId: UUID = UUID(), kind: UpdateEntryKind, bookServerId: String?, fingerprintKey: String?,
        title: String, detail: String, createdAt: Date
    ) {
        self.entryId = entryId
        self.kind = kind.rawValue
        self.bookServerId = bookServerId
        self.fingerprintKey = fingerprintKey
        self.title = title
        self.detail = detail
        self.createdAt = createdAt
    }
}

/// Value snapshot of an `UpdateEntry` for the UI.
struct UpdateEntryRecord: Sendable, Identifiable, Equatable {
    let id: UUID
    let kind: UpdateEntryKind
    let fingerprintKey: String?
    let title: String
    let detail: String
    let createdAt: Date
    let isRead: Bool
    /// The server book id (task 0236: finds the notes behind a teammate row).
    var bookServerId: String? = nil
    /// Task 0245: for a teammate row, who wrote how many notes and when (nil on older rows).
    var team: TeamSessionSummary? = nil
}

/// What a pull or sync failure noticed, before dedupe and title lookup.
struct UpdateDraft: Sendable, Equatable {
    let kind: UpdateEntryKind
    let bookServerId: String?
    var fingerprintKey: String?
    var title: String?
    let detail: String
    /// Task 0236: the teammate annotation ids this draft announces (tied to the row it lands in).
    var noteIds: [String] = []
    /// Task 0245: the writing session this draft is part of (teammate rows only). The row's
    /// `createdAt` is the session's last note time, not the arrival time.
    var session: TeamSessionSpan? = nil
}

extension Notification.Name {
    /// Posted (possibly off main) after the update list changed.
    static let updateCenterDidChange = Notification.Name("updateCenterDidChange")
}
