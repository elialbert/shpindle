// Purpose: Task 0233 — the last picked highlight colour store and its wiring.

import Foundation
import Testing
@testable import Shpindle

@MainActor
struct LastHighlightColorTests {
    private func freshDefaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "LastHighlightColorTests-\(UUID().uuidString)")!
        return d
    }

    @Test func defaultsToYellow() {
        #expect(LastHighlightColor.current(freshDefaults()) == "yellow")
    }

    @Test func recordedColourIsReturned() {
        let d = freshDefaults()
        LastHighlightColor.record("blue", d)
        #expect(LastHighlightColor.current(d) == "blue")
    }

    @Test func unknownNamesAreIgnored() {
        let d = freshDefaults()
        LastHighlightColor.record("green", d)
        LastHighlightColor.record("#ff0000", d)
        #expect(LastHighlightColor.current(d) == "green")
    }

    @Test func corruptStoredValueFallsBackToYellow() {
        let d = freshDefaults()
        d.set("chartreuse", forKey: LastHighlightColor.defaultsKey)
        #expect(LastHighlightColor.current(d) == "yellow")
    }

    @Test func pickingAColourInTheSelectionMenuRecordsIt() {
        let saved = UserDefaults.standard.string(forKey: LastHighlightColor.defaultsKey)
        defer { UserDefaults.standard.set(saved, forKey: LastHighlightColor.defaultsKey) }
        let note = Notification(name: .init("x"), object: nil, userInfo: ["color": "pink"])
        #expect(resolveHighlightColor(from: note) == "pink")
        #expect(LastHighlightColor.current() == "pink")
    }
}
