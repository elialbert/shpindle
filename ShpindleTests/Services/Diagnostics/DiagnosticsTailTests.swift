import Foundation
import Testing
import UIKit
@testable import Shpindle

/// The rolling on-disk log tail, its clean-exit mark and the main-thread watchdog.
@Suite("DiagnosticsTail")
struct DiagnosticsTailTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("tail-\(UUID().uuidString)")

    private func tail(pid: Int32 = 1) -> DiagnosticsTail {
        DiagnosticsTail(directory: directory, pid: pid)
    }

    private func entry(_ n: Int, category: String = "Test", message: String? = nil) -> DiagnosticsLogEntry {
        DiagnosticsLogEntry(date: Date(timeIntervalSince1970: 1_000 + Double(n)), level: .info,
                            category: category, message: message ?? "msg \(n)")
    }

    private func sizeOnDisk() throws -> Int {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "tail" }
            .reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    }

    @Test func tailKeepsOnlyTheNewestLines() throws {
        let first = tail()
        let total = DiagnosticsTail.maxLines * 2
        for n in 1...total { first.append(entry(n)) }
        first.waitUntilWritten()
        let run = try #require(tail(pid: 2).previousRuns().first)
        #expect(run.unsent.count <= DiagnosticsTail.maxLines * 5 / 4)
        #expect(run.unsent.count >= DiagnosticsTail.maxLines / 2)
        #expect(run.unsent.last?.text.hasSuffix("msg \(total)") == true)
    }

    @Test func tailStaysWithinItsByteBound() throws {
        let first = tail()
        let long = String(repeating: "x", count: 1_000)
        for n in 1...1_500 { first.append(entry(n, message: long)) }
        first.waitUntilWritten()
        #expect(try sizeOnDisk() <= DiagnosticsTail.maxBytes)
    }

    @Test func excludedCategoriesNeverReachTheDisk() {
        let first = tail()
        first.append(entry(1, category: "tts"))
        first.append(entry(2))
        first.waitUntilWritten()
        #expect(tail(pid: 2).previousRuns().first?.unsent.count == 1)
    }

    @Test @MainActor func aRunThatNeverLeftTheForegroundIsUnclean() {
        let first = tail()
        first.append(entry(1))
        first.waitUntilWritten()
        #expect(tail(pid: 2).previousRuns().first?.cleanExit == false)
    }

    @Test(arguments: [
        ([UIApplication.didEnterBackgroundNotification], true),
        ([UIApplication.willTerminateNotification], true),
        ([UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification], false),
    ])
    @MainActor func cleanExitFollowsTheAppLifecycle(names: [Notification.Name], clean: Bool) {
        let center = NotificationCenter()
        let first = tail()
        first.append(entry(1))
        let watchdog = MainThreadWatchdog(tail: first)
        first.monitorApp(watchdog: watchdog, center: center)
        for name in names { center.post(name: name, object: nil) }
        watchdog.stop()
        first.waitUntilWritten()
        #expect(tail(pid: 2).previousRuns().first?.cleanExit == clean)
    }

    @Test @MainActor func watchdogWritesAHangWhileTheMainThreadIsBlocked() async throws {
        let first = tail()
        let watchdog = MainThreadWatchdog(
            threshold: 0.2, interval: 0.05,
            onStart: { first.appendDirect("main-hang start") },
            onEnd: { first.appendDirect("main-hang end ms=\($0)") })
        watchdog.start()
        defer { watchdog.stop() }
        try await Task.sleep(for: .milliseconds(150))
        usleep(600_000)                             // the forced hang
        first.waitUntilWritten()
        // Read from disk while the main thread has not run again: what a force-kill would leave.
        let during = tail(pid: 2).previousRuns().first?.unsent.map(\.text) ?? []
        #expect(during.contains { $0.contains("main-hang start") })
        #expect(!during.contains { $0.contains("main-hang end") })

        try await Task.sleep(for: .milliseconds(300))
        first.waitUntilWritten()
        let after = tail(pid: 3).previousRuns().first { $0.pid == 1 }?.unsent.map(\.text) ?? []
        #expect(after.contains { $0.contains("main-hang end ms=") })
    }

    @Test func privateValuesStayPrivateInTheTail() throws {
        let first = tail()
        let logger = TailLogger(subsystem: "test", category: "Test", tail: first)
        let title = "Secret Title"
        logger.info("opened \(title) page \(12) shared \(title, privacy: .public)")
        first.waitUntilWritten()
        let line = try #require(tail(pid: 2).previousRuns().first?.unsent.first)
        #expect(line.text.hasSuffix("opened <private> page 12 shared Secret Title"))
    }

    /// The watermark is in OSLog's clock and the tail has its own: a line uploaded from OSLog
    /// must count as sent in the tail too.
    @Test func linesReadFromTheOSLogCountAsSent() async throws {
        let first = tail()
        let category = "TailClock-\(UUID().uuidString.prefix(8))"
        let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: category, tail: first)
        let start = Date().addingTimeInterval(-1)
        for n in 1...200 { logger.info("clock \(n)") }
        first.waitUntilWritten()
        let uploaded = try await OSLogDiagnosticsSource().recentEntries(since: start, limit: 100_000).filter { $0.category == category }
        #expect(uploaded.count == 200)
        first.markSent(run: first.runID, through: uploaded.map(\.date).max(), directThrough: nil)
        first.waitUntilWritten()
        let left = tail(pid: 2).previousRuns().first?.unsent.map(\.text) ?? []
        #expect(left.isEmpty)
    }
}
