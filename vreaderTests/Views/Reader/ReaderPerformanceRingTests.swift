import Foundation
import Testing
@testable import vreader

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

struct WebFrameProbePolicyTests {
    @Test func backsOffThenCaps() {
        #expect(WebFrameProbePolicy.delay(afterMisses: 0) == .milliseconds(150))
        #expect(WebFrameProbePolicy.delay(afterMisses: 1) == .milliseconds(300))
        #expect(WebFrameProbePolicy.delay(afterMisses: 3) == .milliseconds(1200))
        #expect(WebFrameProbePolicy.delay(afterMisses: 50) == .milliseconds(1200))
        #expect(WebFrameProbePolicy.delay(afterMisses: -1) == .milliseconds(150))
    }

    @Test func nonPaintingWebViewPollsFarFewerThanFixedInterval() {
        var t = 0.0, misses = 0
        while t < WebFrameProbePolicy.deadlineMs {
            let c = WebFrameProbePolicy.delay(afterMisses: misses).components
            t += Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
            misses += 1
        }
        #expect(misses < 20)  // fixed 150 ms interval: 80
    }
}
