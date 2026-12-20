// Purpose: Task 0240 — where the highlight card goes while it edits a note (so its field and
// Save clear the keyboard), and the note-keyboard telemetry's rate limit (a loop reads as a
// count, not a flood).
//
// @coordinates-with: UIKitHighlightPopoverPresenter.swift, NoteKeyboardTelemetry.swift

#if canImport(UIKit)
import UIKit
import Testing
@testable import Shpindle

@MainActor
struct NoteKeyboardPlacementTests {
    /// A 874 pt tall phone with its keyboard top at 546 and a 59 pt status bar.
    private func directions(sourceY: CGFloat, cardHeight: CGFloat = 214) -> UIPopoverArrowDirection {
        UIKitHighlightPopoverPresenter.editingArrowDirections(
            source: CGRect(x: 75, y: sourceY, width: 77, height: 23),
            keyboardTop: 546, safeTop: 59, cardHeight: cardHeight
        )
    }

    @Test func aPassageHighOnThePageKeepsTheCardFreeToOpenBelowIt() {
        #expect(directions(sourceY: 150) == [.up, .down])
    }

    @Test func aMidPagePassageMovesTheEditingCardAboveIt() {
        // Below it: 546 - 439 - 24 = 83 pt, far short of the card; above it: 333 pt.
        #expect(directions(sourceY: 416) == .down)
    }

    @Test func aPassageUnderTheKeyboardPutsTheCardAboveIt() {
        #expect(directions(sourceY: 700) == .down)
    }

    @Test func whenNeitherSideFitsTheRoomierOneWins() {
        // A tall card: above 120 - 59 - 24 = 37 pt, below 546 - 143 - 24 = 379 pt.
        #expect(directions(sourceY: 120, cardHeight: 500) == [.up, .down])
        // Above 480 - 59 - 24 = 397 pt, below 546 - 503 - 24 = 19 pt.
        #expect(directions(sourceY: 480, cardHeight: 500) == .down)
    }

    @Test func theKeyboardIsPlannedFromTheLastOneSeenAtThatWindowHeightElseAPortraitEstimate() {
        typealias P = UIKitHighlightPopoverPresenter
        #expect(P.expectedKeyboardHeight(windowHeight: 1000) == 420)
        P.recordKeyboard(height: 300, windowHeight: 1000)
        #expect(P.expectedKeyboardHeight(windowHeight: 1000) == 300)
        // Another window height (rotation, Split View) does not reuse it.
        #expect(P.expectedKeyboardHeight(windowHeight: 500) == 210)
        // A zero-height report (keyboard gone) is ignored.
        P.recordKeyboard(height: 0, windowHeight: 1000)
        #expect(P.expectedKeyboardHeight(windowHeight: 1000) == 300)
    }
}

struct NoteKeyboardEventLimiterTests {
    @Test func theFirstEventIsLoggedAtOnce() {
        var limiter = NoteKeyboardEventLimiter(window: 5)
        #expect(limiter.record("keyboard shown", at: 100) == 1)
    }

    @Test func aLoopIsFoldedIntoACountReportedAfterTheWindow() {
        var limiter = NoteKeyboardEventLimiter(window: 5)
        #expect(limiter.record("keyboard shown", at: 0) == 1)
        for second in 1...4 {
            #expect(limiter.record("keyboard shown", at: TimeInterval(second)) == nil)
        }
        // Four folded plus this one.
        #expect(limiter.record("keyboard shown", at: 5) == 5)
        #expect(limiter.record("keyboard shown", at: 6) == nil)
    }

    @Test func eventsAreLimitedSeparately() {
        var limiter = NoteKeyboardEventLimiter(window: 5)
        #expect(limiter.record("keyboard shown", at: 0) == 1)
        #expect(limiter.record("keyboard hidden", at: 0.5) == 1)
        #expect(limiter.record("focus gained editor=card", at: 1) == 1)
        #expect(limiter.record("keyboard shown", at: 1) == nil)
    }

    @Test func aLoneEventAfterAQuietSpellIsLoggedAsOne() {
        var limiter = NoteKeyboardEventLimiter(window: 5)
        #expect(limiter.record("keyboard shown", at: 0) == 1)
        #expect(limiter.record("keyboard shown", at: 60) == 1)
    }
}
#endif
