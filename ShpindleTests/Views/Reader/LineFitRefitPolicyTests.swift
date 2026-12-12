// Task 0149: line-fit refits that race a chapter turn, and how long a fit
// waits for the reader bridge after a rotation or a settings change.

import Testing
import Foundation
@testable import Shpindle

/// The gate's calls are mutating, which `#expect` cannot wrap.
private func admitDelayed(_ gate: inout LineFitRefitGate) -> Int? { gate.admit(delayed: true) }
private func admitImmediate(_ gate: inout LineFitRefitGate) -> Bool { gate.admit(delayed: false) != nil }
private func finish(
    _ gate: inout LineFitRefitGate, run: Int, measuredHref: String?, currentHref: String?, measured: Bool
) -> Bool {
    gate.finish(run: run, measuredHref: measuredHref, currentHref: currentHref, measured: measured)
}

@Suite("LineFitRefitGate")
struct LineFitRefitGateTests {
    @Test func chapterTurnDuringADelayedRefitRunsAFitForTheNewChapter() throws {
        var gate = LineFitRefitGate()
        let delayedRun = admitDelayed(&gate)
        let delayed = try #require(delayedRun)
        // The turn's immediate fit is held back while the delayed one waits.
        let r1 = admitImmediate(&gate)
        #expect(!r1)
        #expect(gate.delayedPending)
        // The delayed one measured chapter one; the reader is now in two.
        let r2 = finish(&gate, run: delayed, measuredHref: "ch1.xhtml", currentHref: "ch2.xhtml", measured: true)
        #expect(r2)
        #expect(!gate.delayedPending)
        let r3 = admitImmediate(&gate)
        #expect(r3)
    }

    @Test func pageTurnInTheSameChapterNeedsNoSecondFit() throws {
        var gate = LineFitRefitGate()
        let delayedRun = admitDelayed(&gate)
        let delayed = try #require(delayedRun)
        let r4 = admitImmediate(&gate)
        #expect(!r4)
        let r5 = finish(&gate, run: delayed, measuredHref: "ch1.xhtml", currentHref: "ch1.xhtml", measured: true)
        #expect(!r5)
    }

    @Test func aHeldFitRunsWhenTheDelayedOneMeasuredNothing() throws {
        var gate = LineFitRefitGate()
        let delayedRun = admitDelayed(&gate)
        let delayed = try #require(delayedRun)
        let r6 = admitImmediate(&gate)
        #expect(!r6)
        let r7 = finish(&gate, run: delayed, measuredHref: "ch1.xhtml", currentHref: "ch1.xhtml", measured: false)
        #expect(r7)
    }

    @Test func nothingHeldMeansNoSecondFit() throws {
        var gate = LineFitRefitGate()
        let delayedRun = admitDelayed(&gate)
        let delayed = try #require(delayedRun)
        let r8 = finish(&gate, run: delayed, measuredHref: "ch1.xhtml", currentHref: "ch2.xhtml", measured: false)
        #expect(!r8)
    }

    @Test func aReplacedRunEndsNothing() throws {
        var gate = LineFitRefitGate()
        let firstRun = admitDelayed(&gate)
        let first = try #require(firstRun)
        let r9 = admitImmediate(&gate)
        #expect(!r9)
        // A second settings change replaces the first delayed run; it
        // measures the chapter shown now, which covers the held turn.
        let secondRun = admitDelayed(&gate)
        let second = try #require(secondRun)
        let r10 = finish(&gate, run: first, measuredHref: "ch1.xhtml", currentHref: "ch2.xhtml", measured: true)
        #expect(!r10)
        #expect(gate.delayedPending)
        let r11 = finish(&gate, run: second, measuredHref: "ch2.xhtml", currentHref: "ch2.xhtml", measured: true)
        #expect(!r11)
        #expect(!gate.delayedPending)
    }

    @Test func aDelayedRunThatStopsEarlyStillReleasesTheGate() throws {
        // A fit applied elsewhere (the open check) can stop the delayed run
        // before it measures. Immediate fits must not stay held after it.
        var gate = LineFitRefitGate()
        let delayedRun = admitDelayed(&gate)
        let delayed = try #require(delayedRun)
        let r12 = finish(&gate, run: delayed, measuredHref: nil, currentHref: "ch1.xhtml", measured: false)
        #expect(!r12)
        let r13 = admitImmediate(&gate)
        #expect(r13)
    }

    @Test func resetDropsTheHeldFitAndTheRun() throws {
        var gate = LineFitRefitGate()
        let delayedRun = admitDelayed(&gate)
        let delayed = try #require(delayedRun)
        let r14 = admitImmediate(&gate)
        #expect(!r14)
        gate.reset()
        #expect(!gate.delayedPending)
        let r15 = finish(&gate, run: delayed, measuredHref: "ch1.xhtml", currentHref: "ch2.xhtml", measured: true)
        #expect(!r15)
    }
}

@Suite("LineFitBridgeWait")
struct LineFitBridgeWaitTests {
    private let outgoing = "11111111-1111-1111-1111-111111111111"
    private let replacement = "22222222-2222-2222-2222-222222222222"

    @Test func rotationWithTheOutgoingSpreadWaitsOneAndAHalfSeconds() {
        #expect(LineFitBridgeWait.first(
            delayed: true, afterRotation: true, hasOutgoingInstance: true, afterPreferences: false)
            == .milliseconds(1500))
        #expect(LineFitBridgeWait.first(
            delayed: true, afterRotation: true, hasOutgoingInstance: false, afterPreferences: false)
            == .seconds(6))
    }

    // Outcome 1, the new spread arrives early, is the first wait returning a
    // sample: `second` is not asked. Outcomes 2 and 3:
    @Test func rotationSameSpreadStillVisiblePullsNow() {
        let visible = LineFitBridgeWait.Visible(instance: outgoing, changedSinceBaseline: true)
        #expect(LineFitBridgeWait.second(
            afterRotation: true, outgoingInstance: outgoing, afterPreferences: false, visible: visible) == nil)
    }

    @Test func rotationReplacementLoadingGetsTheLongerDeadline() {
        let other = LineFitBridgeWait.Visible(instance: replacement, changedSinceBaseline: false)
        #expect(LineFitBridgeWait.second(
            afterRotation: true, outgoingInstance: outgoing, afterPreferences: false, visible: other)
            == .milliseconds(4500))
        #expect(LineFitBridgeWait.second(
            afterRotation: true, outgoingInstance: outgoing, afterPreferences: false, visible: nil)
            == .milliseconds(4500))
    }

    @Test func rotationWithoutAnOutgoingSpreadDoesNotWaitAgain() {
        #expect(LineFitBridgeWait.second(
            afterRotation: true, outgoingInstance: nil, afterPreferences: false, visible: nil) == nil)
    }

    @Test func settingsChangeFirstWaitIsShort() {
        #expect(LineFitBridgeWait.first(
            delayed: true, afterRotation: false, hasOutgoingInstance: false, afterPreferences: true)
            == .milliseconds(600))
    }

    @Test func settingsChangeWithNoLayoutChangeSeenPullsNow() {
        let unchanged = LineFitBridgeWait.Visible(instance: outgoing, changedSinceBaseline: false)
        #expect(LineFitBridgeWait.second(
            afterRotation: false, outgoingInstance: nil, afterPreferences: true, visible: unchanged) == nil)
    }

    @Test func settingsChangeSeenWaitsOutTheRestOfTwoSeconds() {
        let changed = LineFitBridgeWait.Visible(instance: outgoing, changedSinceBaseline: true)
        let rest = LineFitBridgeWait.second(
            afterRotation: false, outgoingInstance: nil, afterPreferences: true, visible: changed)
        #expect(rest == .milliseconds(1400))
        #expect(LineFitBridgeWait.second(
            afterRotation: false, outgoingInstance: nil, afterPreferences: true, visible: nil) == rest)
    }

    @Test func otherFitsKeepTheirSingleWait() {
        #expect(LineFitBridgeWait.first(
            delayed: true, afterRotation: false, hasOutgoingInstance: false, afterPreferences: false)
            == .seconds(2))
        #expect(LineFitBridgeWait.first(
            delayed: false, afterRotation: false, hasOutgoingInstance: false, afterPreferences: false)
            == .milliseconds(250))
        #expect(LineFitBridgeWait.second(
            afterRotation: false, outgoingInstance: nil, afterPreferences: false, visible: nil) == nil)
    }
}
