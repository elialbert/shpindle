import Foundation
import Testing
import UIKit
@testable import Shpindle

@MainActor
@Suite(.serialized)
struct ReaderPerformanceRingTests {
    private func record(_ index: Int) {
        let trace = ReaderPerformance(.search, includesBook: false)
        trace.metric("seq", ms: Double(index))
        trace.finish()
    }

    private func sequence() throws -> [Int] {
        try ReaderPerformance.exportText().split(separator: "\n").map { line in
            let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let phases = try #require(object["phasesMs"] as? [String: Double])
            return Int(try #require(phases["seq"]))
        }
    }

    @Test func belowCapacityKeepsInsertionOrder() throws {
        ReaderPerformance.resetSamples()
        for i in 0..<5 { record(i) }
        #expect(try sequence() == [0, 1, 2, 3, 4])
    }

    @Test func wrapDropsOldestAndKeepsOrder() throws {
        ReaderPerformance.resetSamples()
        let cap = ReaderPerformance.capacity
        for i in 0..<(cap + 7) { record(i) }
        let seq = try sequence()
        #expect(seq.count == cap)
        #expect(seq == Array(7..<(cap + 7)))
    }

    @Test func exactlyFullIsOrdered() throws {
        ReaderPerformance.resetSamples()
        let cap = ReaderPerformance.capacity
        for i in 0..<cap { record(i) }
        #expect(try sequence() == Array(0..<cap))
    }

    @Test func firstFinishWins() throws {
        ReaderPerformance.resetSamples()
        let trace = ReaderPerformance(.search, includesBook: false)
        trace.metric("seq", ms: 1)
        trace.finish(completed: true)
        trace.metric("seq", ms: 2)
        trace.finish(completed: false)
        let lines = ReaderPerformance.exportText().split(separator: "\n")
        #expect(lines.count == 1)
        let object = try #require(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(object["completed"] as? Bool == true)
        #expect((object["phasesMs"] as? [String: Double])?["seq"] == 1)
    }

    @Test func exportHasOnlyTimingKeys() throws {
        ReaderPerformance.resetSamples()
        ReaderPerformance.bookBytes = 123
        ReaderPerformance.chapters = 4
        defer { ReaderPerformance.bookBytes = nil; ReaderPerformance.chapters = nil }
        let trace = ReaderPerformance(.openCold)
        trace.finish()
        let line = try #require(ReaderPerformance.exportText().split(separator: "\n").first)
        let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let allowed: Set<String> = ["operation", "bookBytes", "chapters", "completed", "totalMs", "mainCPUMs", "phasesMs"]
        #expect(Set(object.keys).isSubset(of: allowed))
        for forbidden in ["title", "locator", "fingerprint", "timestamp", "date", "href", "author"] {
            #expect(object[forbidden] == nil)
        }
    }
}

@MainActor
struct WebFrameProbePolicyTests {
    @Test func pollDoesNotProbeWhenSceneInactive() async {
        var probes = 0
        await WebFrameProbePolicy.poll(
            elapsedMs: { 0 }, isCurrent: { true }, isActive: { false },
            interval: .milliseconds(1), probe: { probes += 1; return true }
        )
        #expect(probes == 0)
    }

    @Test func pollStopsWhenSceneResigns() async {
        var probes = 0
        var active = true
        await WebFrameProbePolicy.poll(
            elapsedMs: { 0 }, isCurrent: { true }, isActive: { active },
            interval: .milliseconds(1),
            probe: { probes += 1; if probes == 3 { active = false }; return true }
        )
        #expect(probes == 3)
    }

    @Test func pollStopsWhenSupersededOrTargetGone() async {
        var probes = 0
        await WebFrameProbePolicy.poll(
            elapsedMs: { 0 }, isCurrent: { true }, isActive: { true },
            interval: .milliseconds(1), probe: { probes += 1; return probes < 2 }
        )
        #expect(probes == 2)
        var current = true
        probes = 0
        await WebFrameProbePolicy.poll(
            elapsedMs: { 0 }, isCurrent: { current }, isActive: { true },
            interval: .milliseconds(1), probe: { probes += 1; current = false; return true }
        )
        #expect(probes == 1)
    }

    @Test func pollStopsAtDeadline() async {
        var probes = 0
        await WebFrameProbePolicy.poll(
            elapsedMs: { WebFrameProbePolicy.deadlineMs }, isCurrent: { true }, isActive: { true },
            interval: .milliseconds(1), probe: { probes += 1; return true }
        )
        #expect(probes == 0)
    }

    @Test func defaultProviderReadsApplicationState() {
        // The default must follow UIApplication, not a constant.
        #expect(WebFrameProbePolicy.isSceneActive() == (UIApplication.shared.applicationState == .active))
    }
}
