// Purpose: Task 0219 presentation rules for the inbox: day grouping, day titles,
// VoiceOver labels and the bell label.

import Foundation
import Testing
@testable import Shpindle

@MainActor
@Suite("UpdateCenter presentation")
struct UpdateCenterPresentationTests {
    private func record(
        _ kind: UpdateEntryKind = .sharedBook, title: String = "Book", ago: TimeInterval = 0, read: Bool = false
    ) -> UpdateEntryRecord {
        UpdateEntryRecord(
            id: UUID(), kind: kind, fingerprintKey: nil, title: title,
            detail: "Detail", createdAt: Date().addingTimeInterval(-ago), isRead: read
        )
    }

    @Test func tapOnSharedBookWithoutLocalCopyOpensSharedLibrary() {
        let shared = record(.sharedBook)
        #expect(shared.fingerprintKey == nil)
        #expect(UpdateCenterView.tapDestination(for: shared, hasLocalBook: false) == .sharedBook)
        #expect(UpdateCenterView.tapDestination(for: shared, hasLocalBook: true) == .book)
        #expect(UpdateCenterView.tapDestination(for: record(.syncProblem), hasLocalBook: false) == .none)
    }

    @Test func tapOnAMovedBookThatIsGoneSaysItWasRemoved() {
        let moved = UpdateEntryRecord(
            id: UUID(), kind: .positionMoved, fingerprintKey: "epub:abc:1", title: "Book",
            detail: "Detail", createdAt: Date(), isRead: false
        )
        #expect(UpdateCenterView.tapDestination(for: moved, hasLocalBook: false) == .missingBook)
    }

    @Test func groupsByDayNewestFirst() {
        let groups = UpdateCenterView.groupedByDay([
            record(title: "old", ago: 5 * 86_400), record(title: "a", ago: 0), record(title: "b", ago: 1),
        ])
        #expect(groups.count == 2)
        #expect(groups[0].day > groups[1].day)
        #expect(groups[0].entries.count == 2)
    }

    @Test func dayTitlesUseTodayAndYesterday() {
        let cal = Calendar.current
        #expect(UpdateCenterView.dayTitle(cal.startOfDay(for: Date())) == "Today")
        let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: Date()))!
        #expect(UpdateCenterView.dayTitle(yesterday) == "Yesterday")
        let old = cal.date(byAdding: .day, value: -10, to: cal.startOfDay(for: Date()))!
        #expect(UpdateCenterView.dayTitle(old) != "Today")
    }

    @Test func voiceOverLabelMarksUnreadAndSyncSince() {
        let unread = UpdateCenterView.accessibilityLabel(for: record(title: "The Witch"))
        #expect(unread.hasPrefix("Unread. The Witch."))
        let read = UpdateCenterView.accessibilityLabel(for: record(title: "The Witch", read: true))
        #expect(!read.contains("Unread"))
        // The row's own time says when a problem began; the text must not repeat it.
        let problem = UpdateCenterView.detail(for: record(.syncProblem))
        #expect(problem == "Detail")
        #expect(UpdateCenterView.detail(for: record(.positionMoved)) == "Detail")
    }

    @Test func bellLabelCarriesUnreadCount() {
        #expect(LibraryNavBar.updatesAccessibilityLabel(unread: 0) == "Updates")
        #expect(LibraryNavBar.updatesAccessibilityLabel(unread: 3) == "Updates, 3 unread")
    }
}
