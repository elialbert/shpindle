import Foundation
import os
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

    private final class FakeMain: Sendable {
        private let box = OSAllocatedUnfairLock(uncheckedState: (now: UInt64(1_000_000_000),
                                                               blocks: [@Sendable () -> Void](),
                                                               events: [String]()))
        var now: UInt64 { box.withLockUnchecked { $0.now } }
        var events: [String] { box.withLockUnchecked { $0.events } }
        func advance(_ seconds: Double) { box.withLockUnchecked { $0.now += UInt64(seconds * 1e9) } }
        func post(_ block: @escaping @Sendable () -> Void) { box.withLockUnchecked { $0.blocks.append(block) } }
        func record(_ event: String) { box.withLockUnchecked { $0.events.append(event) } }
        func runMain() {
            let blocks = box.withLockUnchecked { state in
                defer { state.blocks = [] }
                return state.blocks
            }
            blocks.forEach { $0() }
        }
        /// Timer interval 1000 s: only the test ticks.
        func watchdog() -> MainThreadWatchdog {
            MainThreadWatchdog(threshold: 2, interval: 1_000, clock: { self.now }, ping: { self.post($0) },
                               onStart: { self.record("start") }, onEnd: { self.record("end \($0)") })
        }
    }

    /// The block begins right after a ping was answered, before the next one is sent.
    @Test func aBlockStartingBetweenPingsIsStillReported() {
        let main = FakeMain()
        let watchdog = main.watchdog()
        watchdog.start()
        defer { watchdog.stop() }
        watchdog.tick()
        main.runMain()
        watchdog.drain()
        main.advance(0.5)       // blocked from the answer on
        watchdog.tick()         // the ping goes out into the block
        main.advance(1.6)       // 2.1 s after the answer, 1.6 s after the ping
        main.runMain()
        watchdog.drain()
        #expect(main.events == ["start", "end 2100"])
    }

    @Test func aHangSeenByTheTimerReportsStartOnceThenEnd() {
        let main = FakeMain()
        let watchdog = main.watchdog()
        watchdog.start()
        defer { watchdog.stop() }
        watchdog.tick()
        main.advance(2.5)
        watchdog.tick()
        watchdog.tick()
        #expect(main.events == ["start"])
        main.advance(0.5)
        main.runMain()
        watchdog.drain()
        #expect(main.events == ["start", "end 3000"])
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

    /// The account boundary is a line in the OS log itself: it has to read back at once.
    @Test func theBoundaryMarkerReadsBackFromTheOSLog() async throws {
        let token = UUID().uuidString
        let source = OSLogDiagnosticsSource()
        source.markBoundary(token)
        let entries = try await source.recentEntries(since: nil, limit: 100_000)
        #expect(entries.contains {
            $0.category == OSLogDiagnosticsSource.boundaryCategory && $0.message == token
        })
    }

    /// The watermark is in OSLog's clock and the tail has its own: a line uploaded from OSLog
    /// must count as sent in the tail too.
    @Test func linesReadFromTheOSLogCountAsSent() async throws {
        let first = tail()
        let category = "TailClock-\(UUID().uuidString.prefix(8))"
        let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: category, tail: first)
        let start = Date().addingTimeInterval(-1)
        for n in 1...200 {
            // Every level the tail keeps: the two copies must render alike to be matched.
            switch n % 4 {
            case 0: logger.info("clock \(n)")
            case 1: logger.notice("clock \(n)")
            case 2: logger.warning("clock \(n)")
            default: logger.fault("clock \(n)")
            }
        }
        first.waitUntilWritten()
        let uploaded = try await OSLogDiagnosticsSource().recentEntries(since: start, limit: 100_000).filter { $0.category == category }
        #expect(uploaded.count == 200)
        first.reserve(run: first.runID, seq: 1, claims: uploaded.compactMap { entry in
            DiagnosticsUploadFilter.text(for: entry).map { .init(id: nil, date: entry.date, text: $0) }
        })
        first.acknowledge(run: first.runID, seq: 1)
        first.waitUntilWritten()
        let left = tail(pid: 2).previousRuns().first?.unsent.map(\.text) ?? []
        #expect(left.isEmpty)
    }
}
