// Purpose: Task 0174 — the Copy Logs tap path: collect → format → pasteboard →
// feedback. A failed read used to look like an empty log (try? swallowed it) and
// nothing showed while the read ran.

import Foundation
import Testing
@testable import Shpindle

private struct CannedSource: DiagnosticsLogSource {
    var entries: [DiagnosticsLogEntry] = []
    var error: Error?
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        if let error { throw error }
        return Array(entries.suffix(limit))
    }
}

private struct Boom: LocalizedError {
    var errorDescription: String? { "store unavailable" }
}

private func line(_ message: String) -> DiagnosticsLogEntry {
    DiagnosticsLogEntry(date: Date(timeIntervalSince1970: 1_700_000_000),
                        level: .info, category: "reader", message: message)
}

@MainActor
@Suite("CopyLogsAction — task 0174")
struct CopyLogsActionTests {

    @Test func tapWithEntries_writesHeaderAndLines_andReportsCount() async {
        let store = DiagnosticsLogStore(source: CannedSource(entries: [line("a"), line("b")]))
        var written: [String] = []
        let result = await CopyLogsAction.run(store: store) { written.append($0) }
        #expect(result == .copied(lines: 2))
        #expect(written.count == 1)
        #expect(written[0].hasPrefix("Shpindle diagnostics"))
        #expect(written[0].contains("[INFO] (reader) a"))
        #expect(result.title(idle: "Copy Logs", copied: "Logs Copied") == "Logs Copied (2 lines)")
    }

    @Test func singleLine_titleIsSingular() {
        #expect(LogCopyFeedback.copied(lines: 1).title(idle: "i", copied: "Logs Copied")
                == "Logs Copied (1 line)")
    }

    @Test func throwingSource_isReportedAsFailure_notEmpty_andPasteboardUntouched() async {
        let store = DiagnosticsLogStore(source: CannedSource(error: Boom()))
        var written: [String] = []
        let result = await CopyLogsAction.run(store: store) { written.append($0) }
        #expect(result == .failed("store unavailable"))
        #expect(written.isEmpty)
        #expect(result.title(idle: "i", copied: "c") == "Couldn't read logs: store unavailable")
    }

    @Test func emptySource_saysNoLines() async {
        let store = DiagnosticsLogStore(source: CannedSource())
        var written: [String] = []
        let result = await CopyLogsAction.run(store: store) { written.append($0) }
        #expect(result == .empty)
        #expect(written.isEmpty)
    }

    @Test func copyingState_hasAVisibleTitle() {
        #expect(LogCopyFeedback.copying.title(idle: "Copy Logs", copied: "c") == "Copying…")
    }

    @Test func storeKeepsTheLoadError_andClearsItOnSuccess() async {
        let failing = DiagnosticsLogStore(source: CannedSource(error: Boom()))
        await failing.load()
        #expect(failing.loadError == "store unavailable")
        let ok = DiagnosticsLogStore(source: CannedSource(entries: [line("x")]))
        await ok.load()
        #expect(ok.loadError == nil)
    }

    @Test func logsFromThePreviousSubsystemAreIncluded() {
        let subsystems = OSLogDiagnosticsSource.subsystems
        #expect(subsystems.contains("com.elialbert.shpindle"))
        #expect(subsystems.contains("com.vreader.app"))
        let predicate = OSLogDiagnosticsSource.predicate()
        #expect(predicate.evaluate(with: ["subsystem": "com.elialbert.shpindle"]))
        #expect(predicate.evaluate(with: ["subsystem": "com.vreader.app"]))
        #expect(!predicate.evaluate(with: ["subsystem": "com.apple.UIKit"]))
    }

    @Test func recentWindowKeepsTheNewest() {
        let kept = OSLogDiagnosticsSource.keepNewest((0..<10).map { line("m\($0)") }, limit: 3)
        #expect(kept.map(\.message) == ["m7", "m8", "m9"])
    }

    @Test func budgetExhaustion_keepsTheNewestEntries() {
        let newestFirst = (0..<10).reversed().map { line("m\($0)") }   // m9 … m0
        var checks = 0
        let kept = OSLogDiagnosticsSource.collectNewest(
            newestFirst, limit: 100, since: nil, expired: { checks += 1; return checks >= 3 })
        #expect(kept.map(\.message) == ["m7", "m8", "m9"])
    }

    @Test func limitAndSince_boundTheResult() {
        let newestFirst = [at("d", 40), at("c", 30), at("b", 20), at("a", 10)]
        let limited = OSLogDiagnosticsSource.collectNewest(
            newestFirst, limit: 2, since: nil, expired: { false })
        #expect(limited.map(\.message) == ["c", "d"])
        let since = OSLogDiagnosticsSource.collectNewest(
            newestFirst, limit: 10, since: Date(timeIntervalSince1970: 25), expired: { false })
        #expect(since.map(\.message) == ["c", "d"])
    }

    // MARK: ascending input (`.reverse` is ignored for the current-process scope)

    private func at(_ m: String, _ t: TimeInterval) -> DiagnosticsLogEntry {
        DiagnosticsLogEntry(date: Date(timeIntervalSince1970: t), level: .info,
                            category: "", message: m)
    }

    @Test func ascending_limitTrimKeepsTheNewest() {
        let oldestFirst = (0..<10).map { at("m\($0)", TimeInterval($0)) }
        let kept = OSLogDiagnosticsSource.collectNewest(
            oldestFirst, limit: 3, since: nil, expired: { false })
        #expect(kept.map(\.message) == ["m7", "m8", "m9"])
    }

    @Test func ascending_sinceSkipsOlderEntries() {
        let oldestFirst = [at("a", 10), at("b", 20), at("c", 30), at("d", 40)]
        let kept = OSLogDiagnosticsSource.collectNewest(
            oldestFirst, limit: 10, since: Date(timeIntervalSince1970: 25), expired: { false })
        #expect(kept.map(\.message) == ["c", "d"])
    }

    @Test func ascending_budgetExpiryReturnsWhatItHas_oldestToNewest() {
        let oldestFirst = (0..<10).map { at("m\($0)", TimeInterval($0)) }
        var checks = 0
        let kept = OSLogDiagnosticsSource.collectNewest(
            oldestFirst, limit: 100, since: nil, expired: { checks += 1; return checks >= 4 })
        #expect(kept.map(\.message) == ["m0", "m1", "m2", "m3"])
    }

    @Test func knownAscendingOrderSurvivesAClockSetBack() {
        let oldestFirst = [at("a", 300), at("b", 1), at("c", 2)]
        let kept = OSLogDiagnosticsSource.collectNewest(
            oldestFirst, limit: 2, since: nil, ascending: true, expired: { false })
        #expect(kept.map(\.message) == ["b", "c"])
    }

    @Test func singleEntryAndEmptyInput() {
        #expect(OSLogDiagnosticsSource.collectNewest(
            [DiagnosticsLogEntry](), limit: 3, since: nil, expired: { false }).isEmpty)
        #expect(OSLogDiagnosticsSource.collectNewest(
            [at("only", 1)], limit: 3, since: nil, expired: { false }).map(\.message) == ["only"])
    }
}
