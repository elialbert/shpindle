import Testing
import Foundation
@testable import Shpindle

@MainActor
@Suite("TeammateAnnotationFeed (0164)")
struct TeammateAnnotationFeedTests {
    private final class Token {}

    private func item(_ id: String) -> TeammateAnnotationDisplay {
        TeammateAnnotationDisplay(
            annotation: TeammateAnnotation(
                id: id, userId: "u", kind: .highlight, quote: "q", note: nil, href: nil,
                progression: nil, totalProgression: nil, page: nil, textBefore: nil, textAfter: nil),
            member: TeamMember(id: "u", initial: "U", colorSlot: 0))
    }

    @Test func publishThenClear() {
        let feed = TeammateAnnotationFeed(), a = Token()
        feed.publish([item("1")], owner: ObjectIdentifier(a))
        #expect(feed.displays.count == 1)
        feed.clear(owner: ObjectIdentifier(a))
        #expect(feed.displays.isEmpty)
    }

    @Test func staleOwnerCannotClearNewReader() {
        let feed = TeammateAnnotationFeed(), old = Token(), new = Token()
        feed.publish([item("1")], owner: ObjectIdentifier(old))
        feed.publish([item("2")], owner: ObjectIdentifier(new))
        feed.clear(owner: ObjectIdentifier(old))
        #expect(feed.displays.map(\.id) == ["2"])
    }
}
