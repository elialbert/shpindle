// Purpose: Task 0235 — the VoiceOver label of the on-page teammate chips names
// the teammate, and counts when there are several or no name is known.

import Testing
@testable import Shpindle

@Suite("TeammateOnPageChips label (task 0235)")
@MainActor
struct TeammateOnPageChipsLabelTests {
    private let sara = TeamMember(id: "a", initial: "S", colorSlot: 1, username: "Sara")
    private let nameless = TeamMember(id: "b", initial: "T", colorSlot: 2)

    @Test func namesASingleTeammate() {
        #expect(TeammateOnPageChips.label(for: [sara]) == "Sara is on this page")
    }

    @Test func countsWhenTheNameIsUnknown() {
        #expect(TeammateOnPageChips.label(for: [nameless]) == "1 teammate is on this page")
    }

    @Test func countsSeveralTeammates() {
        #expect(TeammateOnPageChips.label(for: [sara, nameless]) == "2 teammates are on this page")
    }
}
