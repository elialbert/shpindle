// Task 0188 — the diagnostics uploader against a stubbed transport: flag off, cursor,
// batching, the 2 MB cap, retry and backoff.

import Foundation
import MetricKit
import os
import Testing
@testable import Shpindle

private actor StubServer: ShpindexHTTPTransport {
    struct Posted { let kind: String; let seq: Int; let deviceID: String; let texts: [String]; let bodyBytes: Int }
    var diagnosticsUpload = true
    var meStatus = 200
    var postStatuses: [Int] = []          // consumed in order; empty = 200
    var retryAfter: String?
    private(set) var meCalls = 0
    private(set) var posts: [Posted] = []
    private(set) var attempts = 0
    private var gate: [CheckedContinuation<Void, Never>] = []
    private var holding = false
    var waiting: Int { gate.count }

    /// Posts stop here, after being counted, until `release()`.
    func hold() { holding = true }
    func release() { holding = false; gate.forEach { $0.resume() }; gate = [] }

    func set(flag: Bool) { diagnosticsUpload = flag }
    func set(meStatus: Int) { self.meStatus = meStatus }
    func set(postStatuses: [Int], retryAfter: String? = nil) { self.postStatuses = postStatuses; self.retryAfter = retryAfter }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        if request.url.path == "/v1/me" {
            meCalls += 1
            return .init(statusCode: meStatus, body: Data(#"{"diagnostics_upload":\#(diagnosticsUpload)}"#.utf8))
        }
        attempts += 1
        if holding { await withCheckedContinuation { gate.append($0) } }
        let status = postStatuses.isEmpty ? 200 : postStatuses.removeFirst()
        if status != 200 {
            return .init(statusCode: status, headers: retryAfter.map { ["Retry-After": $0] } ?? [:])
        }
        let json = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any] ?? [:]
        let lines = (json["lines"] as? [[String: String]] ?? []).map { $0["text"] ?? "" }
        posts.append(.init(kind: json["kind"] as? String ?? "", seq: json["batch_seq"] as? Int ?? -1,
                           deviceID: json["device_id"] as? String ?? "", texts: lines,
                           bodyBytes: request.body?.count ?? 0))
        return .init(statusCode: 200, body: Data(#"{"accepted":1,"duplicate":false}"#.utf8))
    }
}

private struct StubLogs: DiagnosticsLogSource {
    let entries: [DiagnosticsLogEntry]
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        entries.filter { entry in since.map { entry.date >= $0 } ?? true }
    }
}

/// A log that keeps entries in the order written, whatever their dates say.
private final class OrderedLogs: DiagnosticsLogSource {
    private let entries = OSAllocatedUnfairLock(initialState: [DiagnosticsLogEntry]())
    private let hidesMarkers = OSAllocatedUnfairLock(initialState: false)
    func write(_ entry: DiagnosticsLogEntry) { entries.withLock { $0.append(entry) } }
    func hideMarkers(_ hide: Bool) { hidesMarkers.withLock { $0 = hide } }
    func evict(where gone: @Sendable (DiagnosticsLogEntry) -> Bool) { entries.withLock { $0.removeAll(where: gone) } }
    func markBoundary(_ token: String) {
        if hidesMarkers.withLock({ $0 }) { return }
        write(.init(date: Date(timeIntervalSince1970: 1_800_000_000), level: .notice,
                    category: OSLogDiagnosticsSource.boundaryCategory, message: token))
    }
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        entries.withLock { Array($0.filter { entry in since.map { entry.date >= $0 } ?? true }.suffix(limit)) }
    }
}

/// A log source that parks inside `recentEntries` until released.
private actor GatedLogs: DiagnosticsLogSource {
    let entries: [DiagnosticsLogEntry]
    private(set) var waiting = 0
    private var gate: [CheckedContinuation<Void, Never>] = []
    init(entries: [DiagnosticsLogEntry]) { self.entries = entries }
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        waiting += 1
        await withCheckedContinuation { gate.append($0) }
        return entries
    }
    func release() { gate.forEach { $0.resume() }; gate = [] }
}

private struct Clock: Sendable {
    private let current = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { current.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private func entry(_ n: Int, _ message: String = "msg", category: String = "Test") -> DiagnosticsLogEntry {
    .init(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(n)), level: .info, category: category, message: "\(message) \(n)")
}

private struct Fixture {
    let server = StubServer()
    let buffer = PerformanceUploadBuffer()
    let clock = Clock()
    let suite = "DiagnosticsUploaderTests.\(UUID().uuidString)"
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    var account: String? = "https://a.example\nuser"

    func uploader(logs: [DiagnosticsLogEntry] = [], account: String? = "https://a.example\nuser") -> DiagnosticsUploader {
        let clock = clock
        return DiagnosticsUploader(
            credentials: {
                account.map { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: $0) }
            },
            transport: server, defaults: defaults, perf: buffer, logSource: StubLogs(entries: logs),
            now: { clock.now }, appVersion: "1.0", build: "9")
    }
}

private func sample() -> ReaderPerformance.Sample {
    .init(operation: .tapForward, bookBytes: nil, chapters: nil, completed: true, totalMs: 12, mainCPUMs: 3, phasesMs: ["a": 1])
}

@Suite("DiagnosticsUploader")
struct DiagnosticsUploaderTests {
    @Test func flagOffSendsNothingAndStopsCapturing() async {
        let f = Fixture()
        await f.server.set(flag: false)
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader(logs: [entry(1)])
        await uploader.flush(.foreground)
        #expect(await f.server.attempts == 0)
        #expect(await f.server.meCalls == 1)
        #expect(f.buffer.isCapturing == false)
        #expect(await uploader.isEnabled() == false)
    }

    @Test func noAccountSendsNothingAndAsksNothing() async {
        let f = Fixture()
        let uploader = f.uploader(logs: [entry(1)], account: nil)
        f.buffer.setCapturing(true)
        await uploader.flush(.foreground)
        #expect(await f.server.meCalls == 0)
        #expect(await f.server.attempts == 0)
        #expect(f.buffer.isCapturing == false)
    }

    @Test func eachLineIsSentOnceAcrossFlushes() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        f.buffer.append(sample())
        let uploader = f.uploader(logs: [entry(1), entry(2)])
        await uploader.flush(.foreground)
        await uploader.flush(.periodic)
        let posts = await f.server.posts
        #expect(posts.filter { $0.kind == "perf" }.flatMap(\.texts).count == 2)
        #expect(posts.filter { $0.kind == "log" }.flatMap(\.texts).count == 2)
        #expect(posts.count == 2)
        #expect(posts.first { $0.kind == "log" }?.texts.first?.contains("[INFO] (Test) msg 1") == true)
    }

    @Test func batchSeqIncreasesAndDeviceIDIsStable() async {
        let f = Fixture()
        let uploader = f.uploader(logs: [entry(1)])
        await uploader.flush(.foreground)
        f.buffer.append(sample())   // not capturing yet? the flush turned capture on
        f.buffer.append(sample())
        await uploader.flush(.periodic)
        let again = f.uploader(logs: [])
        f.buffer.append(sample())
        await again.flush(.foreground)
        let posts = await f.server.posts
        let perf = posts.filter { $0.kind == "perf" }
        #expect(perf.map(\.seq) == [1, 2])
        #expect(Set(posts.map(\.deviceID)).count == 1)
        #expect(posts.first { $0.kind == "log" }?.seq == 1)
    }

    @Test func largeQueuesSplitIntoBatchesOfAtMost5000LinesAndUnderTheBodyCap() async {
        let f = Fixture()
        let uploader = f.uploader()
        await uploader.flush(.foreground)    // learns the flag
        await uploader.enqueue((0..<5200).map { .init(ts: "t", text: "x\($0)") }, kind: .log)
        await f.server.set(postStatuses: [])
        await uploader.flush(.periodic)
        let posts = await f.server.posts.filter { $0.kind == "log" }
        #expect(posts.map(\.texts.count) == [5000, 200])

        let big = String(repeating: "y", count: 3000)
        await uploader.enqueue((0..<600).map { _ in .init(ts: "t", text: big) }, kind: .log)
        await uploader.flush(.periodic)
        let more = await f.server.posts.filter { $0.kind == "log" }.dropFirst(2)
        #expect(more.count >= 2)
        #expect(more.allSatisfy { $0.texts.reduce(0) { $0 + $1.utf8.count } <= DiagnosticsUploader.maxBatchBytes })
    }

    @Test func pendingIsCappedAndDropsTheOldest() async {
        let f = Fixture()
        let uploader = f.uploader()
        let line = String(repeating: "z", count: 1000)
        await uploader.flush(.foreground)    // binds the account (binding clears pending)
        await uploader.enqueue((0..<3000).map { .init(ts: "t", text: "\($0) " + line) }, kind: .perf)
        let kept = await uploader.pendingCount(.perf)
        #expect(kept < 3000)
        #expect(kept * 1000 <= DiagnosticsUploader.maxPendingBytes)
        #expect(kept > 1500)
        await uploader.flush(.periodic)
        let texts = await f.server.posts.filter { $0.kind == "perf" }.flatMap(\.texts)
        #expect(texts.last?.hasPrefix("2999 ") == true)
        #expect(texts.first?.hasPrefix("0 ") == false)
    }

    @Test func offlineKeepsTheBatchAndRetriesItWithTheSameSeqAfterBackoff() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader()
        await f.server.set(postStatuses: [500])
        await uploader.flush(.foreground)
        #expect(await f.server.attempts == 1)
        #expect(await uploader.inflight(.perf)?.seq == 1)
        await uploader.flush(.periodic)                 // inside the backoff: no request
        #expect(await f.server.attempts == 1)
        f.clock.advance(61)
        await uploader.flush(.periodic)
        let posts = await f.server.posts
        #expect(posts.count == 1)
        #expect(posts.first?.seq == 1)
        #expect(await uploader.inflight(.perf) == nil)
    }

    @Test func tooManyRequestsHonoursRetryAfter() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader()
        await f.server.set(postStatuses: [429], retryAfter: "600")
        await uploader.flush(.foreground)
        f.clock.advance(300)
        await uploader.flush(.periodic)
        #expect(await f.server.attempts == 1)
        f.clock.advance(301)
        await uploader.flush(.periodic)
        #expect(await f.server.posts.count == 1)
    }

    @Test func forbiddenBacksOffAndReadsTheFlagAgain() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader()
        await f.server.set(postStatuses: [403])
        await uploader.flush(.foreground)
        await f.server.set(flag: false)
        f.clock.advance(600)
        await uploader.flush(.periodic)       // still backing off (15 min)
        #expect(await f.server.meCalls == 1)
        f.clock.advance(400)
        await uploader.flush(.periodic)
        #expect(await f.server.meCalls == 2)
        #expect(await uploader.isEnabled() == false)
        #expect(await f.server.posts.isEmpty)
    }

    @Test func aRejectedBatchIsDroppedSoItCannotWedgeTheQueue() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader()
        await f.server.set(postStatuses: [422])
        await uploader.flush(.foreground)
        #expect(await uploader.inflight(.perf) == nil)
        #expect(await uploader.pendingCount(.perf) == 0)
    }

    @Test func switchingAccountDropsPendingLines() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let first = f.uploader(account: "A")
        await f.server.set(postStatuses: [500])
        await first.flush(.foreground)
        #expect(await first.inflight(.perf) != nil)
        // Same uploader, new account: build one whose credentials change.
        let box = OSAllocatedUnfairLock(initialState: "A")
        let clock = f.clock
        let uploader = DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: box.withLock { $0 }) },
            transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: nil, now: { clock.now })
        await f.server.set(postStatuses: [500])
        f.buffer.append(sample())
        await uploader.flush(.foreground)
        #expect(await uploader.inflight(.perf) != nil)
        box.withLock { $0 = "B" }
        f.clock.advance(3600)
        await uploader.flush(.accountChanged)
        let posts = await f.server.posts
        #expect(posts.isEmpty)        // A's line was not sent to B
        #expect(await uploader.inflight(.perf) == nil)
    }
}

extension DiagnosticsUploaderTests {
    /// Credentials the test can swap, and the uploader built on them.
    private func switchable(_ f: Fixture, logs: [DiagnosticsLogEntry] = [], key: String = "A")
        -> (DiagnosticsUploader, OSAllocatedUnfairLock<String>) {
        let box = OSAllocatedUnfairLock(initialState: key)
        let clock = f.clock
        let uploader = DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: box.withLock { $0 }) },
            transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: StubLogs(entries: logs),
            now: { clock.now }, appVersion: "1.0", build: "9")
        return (uploader, box)
    }

    @Test func overlappingFlushesAllFinish() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader(logs: [entry(1)])
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { await uploader.flush(.periodic) } }
        }
        let posts = await f.server.posts
        #expect(posts.filter { $0.kind == "perf" }.count == 1)
        #expect(posts.filter { $0.kind == "log" }.count == 1)
        await uploader.flush(.periodic)    // and the chain is still usable
    }

    @Test func accountChangeStopsAFlushThatIsAlreadySending() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader(logs: [entry(-1)])
        await f.server.hold()
        let inFlight = Task { await uploader.flush(.foreground) }
        for _ in 0..<300 where await f.server.waiting == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(await f.server.waiting == 1)
        await uploader.accountChanged()                 // while the POST is out
        await f.server.release()
        await inFlight.value
        #expect(await f.server.attempts == 1)           // the log batch was never sent
        #expect(await uploader.pendingCount(.log) == 0)
        #expect(await uploader.inflight(.perf) == nil)
    }

    @Test func aNewAccountGetsNothingFromBeforeItsSignIn() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let (uploader, key) = switchable(f, logs: [entry(-20), entry(-10)])
        await uploader.flush(.foreground)
        #expect(await f.server.posts.count == 2)        // A got its perf + both logs
        // A's undrained leftovers, then the switch.
        f.buffer.append(sample())
        await uploader.accountChanged()
        key.withLock { $0 = "B" }
        f.clock.advance(5)
        f.buffer.append(sample())                        // after the boundary: B's
        await uploader.flush(.accountChanged)
        let posts = await f.server.posts
        #expect(posts.count == 3)
        #expect(posts.last?.kind == "perf")
        #expect(posts.last?.texts.count == 1)
        #expect(await f.server.posts.filter { $0.kind == "log" }.count == 1)   // nothing re-sent
    }

    /// A's lines were stamped by a clock five minutes fast, which was then set back.
    @Test func linesBeforeTheBoundaryStayOutWhateverTheClockSaid() async {
        let f = Fixture()
        let logs = OrderedLogs()
        let clock = f.clock
        let key = OSAllocatedUnfairLock(initialState: "A")
        let uploader = DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: key.withLock { $0 }) },
            transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: logs,
            now: { clock.now }, appVersion: "1.0", build: "9")
        logs.write(entry(300, "a-sent"))
        await uploader.flush(.foreground)
        logs.write(entry(301, "a-unsent"))
        await uploader.accountChanged()
        key.withLock { $0 = "B" }
        logs.write(entry(1, "b-first"))
        await uploader.flush(.accountChanged)
        logs.write(entry(2, "b-second"))
        await uploader.flush(.periodic)
        let texts = await f.server.posts.filter { $0.kind == "log" }.flatMap(\.texts)
        #expect(texts.map { String($0.split(separator: ")").last ?? "") } == [" a-sent 300", " b-first 1", " b-second 2"])
    }

    /// A full read that holds neither the marker nor anything read before may be all old.
    @Test func aFullFetchWithoutTheCursorSendsNothing() async {
        let f = Fixture()
        let logs = OrderedLogs()
        let uploader = uploader(f, logs: logs)
        await uploader.flush(.foreground)
        logs.hideMarkers(true)
        for n in 1...DiagnosticsUploader.logFetchLimit { logs.write(entry(n, "a")) }
        await uploader.accountChanged()
        await uploader.flush(.accountChanged)
        #expect(await f.server.posts.isEmpty)
        logs.hideMarkers(false)
        await uploader.flush(.periodic)          // still lost: marks again, sends nothing
        #expect(await f.server.posts.isEmpty)
        logs.write(entry(9_000, "b"))
        await uploader.flush(.periodic)
        #expect(await f.server.posts.flatMap(\.texts).map { $0.hasSuffix(" b 9000") } == [true])
    }

    @Test func theBoundaryStillHoldsAfterTheLinesReadSinceAreEvicted() async {
        let f = Fixture()
        let logs = OrderedLogs()
        let uploader = uploader(f, logs: logs)
        logs.write(entry(1, "a"))
        await uploader.accountChanged()
        logs.write(entry(2, "b"))
        await uploader.flush(.accountChanged)
        logs.evict { $0.message == "b 2" }
        logs.write(entry(3, "b"))
        await uploader.flush(.periodic)
        let texts = await f.server.posts.flatMap(\.texts)
        #expect(texts.map { String($0.suffix(3)) } == ["b 2", "b 3"])
    }

    private func uploader(_ f: Fixture, logs: OrderedLogs) -> DiagnosticsUploader {
        let clock = f.clock
        return DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: "A") },
            transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: logs,
            now: { clock.now }, appVersion: "1.0", build: "9")
    }

    @Test func retryAfterLongerThanAnHourIsHonoured() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader()
        await f.server.set(postStatuses: [429], retryAfter: "7200")
        await uploader.flush(.foreground)
        f.clock.advance(3700)
        await uploader.flush(.periodic)
        #expect(await f.server.attempts == 1)
        f.clock.advance(3600)
        await uploader.flush(.periodic)
        #expect(await f.server.posts.count == 1)
    }

    @Test func aFlushSuspendedMidCollectionDoesNotPostAfterInvalidation() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let logs = GatedLogs(entries: [entry(1), entry(2)])
        let clock = f.clock
        let uploader = DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: "A") },
            transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: logs,
            now: { clock.now }, appVersion: "1.0", build: "9")
        let inFlight = Task { await uploader.flush(.foreground) }
        for _ in 0..<300 where await logs.waiting == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(await logs.waiting == 1)
        await uploader.accountChanged()          // returns only once the session is dropped
        await logs.release()
        await inFlight.value
        #expect(await f.server.attempts == 0)
        #expect(await uploader.pendingCount(.log) == 0)
        #expect(await uploader.pendingCount(.perf) == 0)
    }

    @Test func aHugeRetryAfterIsClampedToADayAndDoesNotTrap() async {
        let f = Fixture()
        f.buffer.setCapturing(true)
        f.buffer.append(sample())
        let uploader = f.uploader()
        await f.server.set(postStatuses: [429], retryAfter: "9223372036854775807")
        await uploader.flush(.foreground)
        f.clock.advance(86_000)
        await uploader.flush(.periodic)
        #expect(await f.server.attempts == 1)    // still waiting
        f.clock.advance(500)
        await uploader.flush(.periodic)
        #expect(await f.server.attempts == 2)    // a day, not forever
    }

    @Test func readAloudTextNeverLeavesUnderAnyTTSCategory() async {
        let f = Fixture()
        let lines = [
            #"read aloud start: anchor=OEBPS/ch1.xhtml quote="Call me Ishmael" offset=12 reads="Some years ago""#,
            #"read aloud page: first words="Loomings Call me Ishmael" start(page)="Call me Ishmael""#,
        ]
        var entries: [DiagnosticsLogEntry] = []
        for (i, text) in lines.enumerated() {
            entries.append(.init(date: Date(timeIntervalSince1970: 1_800_000_001 + Double(i)), level: .info, category: "tts", message: text))
            entries.append(.init(date: Date(timeIntervalSince1970: 1_800_000_011 + Double(i)), level: .info, category: "TTS", message: text))
        }
        entries.append(.init(date: Date(timeIntervalSince1970: 1_800_000_020), level: .info, category: "Other", message: "fine"))
        let uploader = f.uploader(logs: entries)
        await uploader.flush(.foreground)
        let texts = await f.server.posts.filter { $0.kind == "log" }.flatMap(\.texts)
        #expect(texts.count == 1)
        for secret in ["Ishmael", "Some years", "Loomings", "read aloud"] {
            #expect(!texts.contains { $0.contains(secret) })
        }
    }

    @Test func escapeHeavyBatchesStayUnderTheEncodedBodyCap() async {
        let f = Fixture()
        let uploader = f.uploader()
        await uploader.flush(.foreground)
        let quotes = String(repeating: "\"", count: 4000)    // 4000 bytes raw, 8000 encoded
        await uploader.enqueue((0..<200).map { _ in .init(ts: "t", text: quotes) }, kind: .log)
        await uploader.flush(.periodic)
        let posts = await f.server.posts.filter { $0.kind == "log" }
        #expect(posts.count >= 2)
        #expect(posts.allSatisfy { $0.bodyBytes < 1_048_576 })
        #expect(posts.flatMap(\.texts).count == 200)
    }

    @Test func linesAreCutToFourKiBOfUTF8OnACharacterBoundary() async {
        let f = Fixture()
        let uploader = f.uploader()
        await uploader.flush(.foreground)
        await uploader.enqueue([.init(ts: "t", text: String(repeating: "é", count: 3000)),
                                .init(ts: "t", text: "ok")], kind: .log)
        await uploader.flush(.periodic)
        let texts = await f.server.posts.filter { $0.kind == "log" }.flatMap(\.texts)
        #expect(texts.count == 2)
        #expect(texts[0].utf8.count == 4096)
        #expect(texts[0].allSatisfy { $0 == "é" })
        #expect(DiagnosticsUploader.truncated("a😀", toBytes: 3) == "a")
    }

    @Test func bookTextNeverLeavesInAnyCategory() async {
        let f = Fixture()
        let leaky: [DiagnosticsLogEntry] = [
            .init(date: Date(timeIntervalSince1970: 1_800_000_001), level: .info, category: "reopen",
                  message: #"reopen shown 3 text="The whale surfaced""#),
            .init(date: Date(timeIntervalSince1970: 1_800_000_002), level: .info, category: "Other",
                  message: #"reopen reflowed 4 text="Call me Ishmael" was="Chapter I" anchor=12/30 "Loomings""#),
            .init(date: Date(timeIntervalSince1970: 1_800_000_003), level: .info, category: "Other", message: "fine"),
        ]
        let uploader = f.uploader(logs: leaky)
        await uploader.flush(.foreground)
        let texts = await f.server.posts.filter { $0.kind == "log" }.flatMap(\.texts)
        #expect(texts.count == 2)
        for secret in ["whale", "Ishmael", "Chapter I", "Loomings"] {
            #expect(!texts.contains { $0.contains(secret) })
        }
        #expect(texts.last?.hasSuffix("fine") == true)
    }
}

@Suite("PerformanceUploadBuffer")
struct PerformanceUploadBufferTests {
    @Test func holdsNothingUntilCapturingAndDrainsOnce() {
        let buffer = PerformanceUploadBuffer()
        buffer.append(sample())
        #expect(buffer.drain().isEmpty)
        buffer.setCapturing(true)
        buffer.append(sample())
        #expect(buffer.drain().count == 1)
        #expect(buffer.drain().isEmpty)
    }

    @Test func dropsTheOldestPastTheCap() {
        let buffer = PerformanceUploadBuffer()
        buffer.setCapturing(true)
        for i in 0..<(PerformanceUploadBuffer.maxRecords + 10) {
            buffer.append(.init(operation: .tapForward, bookBytes: nil, chapters: nil, completed: true,
                                totalMs: Double(i), mainCPUMs: 0, phasesMs: [:]))
        }
        let drained = buffer.drain()
        #expect(drained.count == PerformanceUploadBuffer.maxRecords)
        #expect(drained.first?.sample.totalMs == 10)
    }

    @Test func drainsInOrderAfterWrappingAndKeepsWorking() {
        let buffer = PerformanceUploadBuffer()
        buffer.setCapturing(true)
        for i in 0..<(PerformanceUploadBuffer.maxRecords + 3) {
            buffer.append(.init(operation: .tapForward, bookBytes: nil, chapters: nil, completed: true,
                                totalMs: Double(i), mainCPUMs: 0, phasesMs: [:]))
        }
        #expect(buffer.drain().map(\.sample.totalMs).first == 3)
        buffer.append(sample())
        buffer.append(sample())
        #expect(buffer.drain().count == 2)
    }

    @Test func turningCaptureOffDropsWhatWasHeld() {
        let buffer = PerformanceUploadBuffer()
        buffer.setCapturing(true)
        buffer.append(sample())
        buffer.setCapturing(false)
        buffer.setCapturing(true)
        #expect(buffer.drain().isEmpty)
    }
}

// MARK: - Task 0189: MetricKit reports and the launch heartbeat

private let crashFixture = Data(#"""
{"timeStampBegin":"2026-12-11 00:00:00","timeStampEnd":"2026-12-12 00:00:00",
 "crashDiagnostics":[{"version":"1.0.0","diagnosticMetaData":{"appBuildVersion":"42","exceptionType":1},
   "callStackTree":{"callStackPerThread":false,"callStacks":[]}}],
 "hangDiagnostics":[{"version":"1.0.0","diagnosticMetaData":{"hangDuration":"2.5 sec"}}]}
"""#.utf8)

private let metricsFixture = Data(#"""
{"timeStampBegin":"2026-12-11","timeStampEnd":"2026-12-12",
 "applicationLaunchMetrics":{"histogrammedTimeToFirstDrawKey":{"histogramNumBuckets":1}},
 "memoryMetrics":{"peakMemoryUsage":"310000 kB"}}
"""#.utf8)

@Suite("MetricKit reports")
struct MetricKitReportTests {
    @Test func diagnosticPayloadBecomesOneJSONLinePerDiagnostic() throws {
        let lines = MetricKitReport.diagnosticLines(fromJSON: crashFixture)
        #expect(lines.count == 2)
        let first = try #require(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(first["category"] as? String == "crashDiagnostics")
        #expect(first["timeStampEnd"] as? String == "2026-12-12 00:00:00")
        #expect(lines[1].contains("hangDiagnostics"))
    }

    @Test func metricPayloadBecomesOneLine() {
        let lines = MetricKitReport.metricLines(fromJSON: metricsFixture)
        #expect(lines.count == 1)
        #expect(lines[0].contains("peakMemoryUsage"))
    }

    @Test func garbageAndEmptyPayloadsGiveNoLines() {
        #expect(MetricKitReport.diagnosticLines(fromJSON: Data("nope".utf8)).isEmpty)
        #expect(MetricKitReport.metricLines(fromJSON: Data("[1]".utf8)).isEmpty)
        #expect(MetricKitReport.diagnosticLines(fromJSON: Data("{}".utf8)).isEmpty)
    }

    private func framesPayload(count: Int) throws -> Data {
        let frames = (0..<count).map { i -> [String: Any] in
            ["binaryUUID": "6A8CB813-45F6-3652-AD33-778FD1EAB196", "binaryName": "Shpindle",
             "offsetIntoBinaryTextSegment": 100_000 + i, "address": 4_300_000_000 + i]
        }
        return try JSONSerialization.data(withJSONObject: ["crashDiagnostics": [[
            "callStackTree": ["callStacks": [["threadAttributed": true, "callStackRootFrames": frames]]],
        ]]])
    }

    @Test func aBigCallStackIsSplitIntoOrderedPartsThatFitTheServerLimit() throws {
        let lines = MetricKitReport.diagnosticLines(fromJSON: try framesPayload(count: 400))
        #expect(lines.count > 1)
        #expect(lines.allSatisfy { $0.utf8.count <= DiagnosticsUploader.maxLineBytes })
        #expect(lines[0].hasPrefix("part 1/\(lines.count) id="))
        // The parts put back together are the original record.
        let joined = lines.map { String($0.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)[3]) }.joined()
        #expect(joined.contains("\"offsetIntoBinaryTextSegment\":100399"))
        #expect(try JSONSerialization.jsonObject(with: Data(joined.utf8)) is [String: Any])
    }

    @Test func aHugeRecordIsCappedAndMarkedTruncated() throws {
        let lines = MetricKitReport.diagnosticLines(fromJSON: try framesPayload(count: 2900))
        #expect(lines.allSatisfy { $0.contains(" truncated ") })
        #expect(lines.reduce(0) { $0 + $1.utf8.count } < MetricKitReport.maxRecordBytes + 4096)
    }

    @Test func oversizedInputIsReplacedByANoteWithoutParsing() {
        let big = Data(repeating: 0x20, count: MetricKitReport.maxInputBytes + 1)
        let lines = MetricKitReport.diagnosticLines(fromJSON: big)
        #expect(lines.count == 1 && lines[0].contains("oversized"))
        #expect(MetricKitReport.metricLines(fromJSON: big).count == 1)
    }

    @Test func outputIsBoundedByRecordCountAndAggregateBytes() throws {
        let item: [String: Any] = ["diagnosticMetaData": ["exceptionType": 1]]
        let payload = try JSONSerialization.data(withJSONObject: [
            "crashDiagnostics": Array(repeating: item, count: 500),
        ])
        #expect(MetricKitReport.diagnosticLines(fromJSON: payload).count == MetricKitReport.maxRecords)
    }

    /// Free text a crash report can carry: a book sentence, an email, an ObjC exception reason.
    private static let secretSentence = "Call me Ishmael, said the reader at qa.secret.reader@example.com"

    @Test func freeTextNeverReachesTheOutput() throws {
        let s = Self.secretSentence
        let diagnostic: [String: Any] = [
            "version": s,
            "diagnosticMetaData": [
                "appBuildVersion": "42", "exceptionType": 6, "exceptionCode": 0, "signal": 6,
                "terminationReason": "Namespace SIGNAL, Code 6",
                "objectiveCexceptionReason": [
                    "composedMessage": s, "message": s, "arguments": [s], "exceptionType": "NSInvalidArgumentException",
                    "className": s, "name": s,
                ],
                "exceptionReason": s, "message": s, "appVersion": s, "osVersion": "iPhone OS 27.2 (24A100)",
                "hangDuration": s, "somethingNew": s,
            ],
            "callStackTree": [
                "callStackPerThread": true, "extra": s,
                "callStacks": [[
                    "threadAttributed": true, "note": s,
                    "callStackRootFrames": [[
                        "binaryUUID": "6A8CB813-45F6-3652-AD33-778FD1EAB196", "binaryName": s,
                        "symbolName": s, "offsetIntoBinaryTextSegment": 123, "sampleCount": 1,
                        "subFrames": [["binaryName": "Shpindle", "binaryUUID": s, "address": 7, "symbol": s]],
                    ]],
                ]],
            ],
        ]
        let crash = try JSONSerialization.data(withJSONObject: [
            "timeStampBegin": "2026-12-11 00:00:00", "timeStampEnd": s, "crashDiagnostics": [diagnostic],
            "hangDiagnostics": [["diagnosticMetaData": ["hangDuration": s, "terminationReason": s]]],
        ])
        let metrics = try JSONSerialization.data(withJSONObject: [
            "timeStampBegin": "2026-12-11", "note": s, s: 1, "latestApplicationVersion": s,
            "memoryMetrics": ["peakMemoryUsage": "310000 kB", "label": s, "list": [s, 5]],
        ])
        let out = MetricKitReport.diagnosticLines(fromJSON: crash) + MetricKitReport.metricLines(fromJSON: metrics)
        #expect(!out.isEmpty)
        let all = out.joined(separator: "\n")
        for needle in ["Ishmael", "example.com", "qa.secret", "reader", "NSInvalidArgument", "composedMessage", "symbolName"] {
            #expect(!all.contains(needle), "leaked \(needle)")
        }
        // The safe fields survive.
        #expect(all.contains("\"exceptionType\":6"))
        #expect(all.contains("Namespace SIGNAL, Code 6"))
        #expect(all.contains("6A8CB813-45F6-3652-AD33-778FD1EAB196"))
        #expect(all.contains("\"offsetIntoBinaryTextSegment\":123"))
        #expect(all.contains("310000 kB"))
    }

    @Test func metricsKeepKnownPathsOnlyAndNoUnknownStrings() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "timeStampBegin": "2026-12-11", "latestApplicationVersion": "Call me Ishmael",
            "Call_me_Ishmael": 1, "token": "sk_live_ABCDEF123456", "short": "hi",
            "signpostMetrics": [["signpostCategory": "123secret", "signpostName": "123secret", "signpostIntervalData": ["x": 1]]],
            "metaData": ["osVersion": "secret words (x)", "extra": "123secret"],
            "memoryMetrics": ["peakMemoryUsage": "310000 kB", "averageSuspendedMemory": ["averageValue": "abc123secret", "sampleCount": 3],
                              "unknownThing": "123secret"],
            "cpuMetrics": ["cumulativeCPUTime": "12 sec", "123secret": 5],
            "applicationLaunchMetrics": ["histogrammedTimeToFirstDrawKey": [
                "histogramNumBuckets": 1, "histogramValue": ["0": ["bucketStart": "0 ms", "bucketEnd": "100 ms", "bucketCount": 4], "x": 1]]],
        ])
        let all = MetricKitReport.metricLines(fromJSON: payload).joined(separator: "\n")
        for needle in ["Ishmael", "123secret", "sk_live", "short", "signpost", "hi\"", "secret words", "unknownThing"] {
            #expect(!all.contains(needle), "leaked \(needle)")
        }
        for kept in ["310000 kB", "12 sec", "100 ms", "\"bucketCount\":4", "\"sampleCount\":3"] {
            #expect(all.contains(kept), "lost \(kept)")
        }
    }

    @Test func identityStringsAreKeptOnlyWhenTheyAreOurOwn() throws {
        let meta: [String: Any] = [
            "appBuildVersion": "42 (skliveABC123)", "osVersion": "Ishmael 27.2 (secretTOKEN)",
            "deviceType": "secretTOKEN1,1", "regionFormat": "key", "bundleIdentifier": "sk-live.ABCDEF123456",
            "platformArchitecture": "arm64", "appVersion": "9.9.9 (tok)",
        ]
        let crash = try JSONSerialization.data(withJSONObject: [
            "crashDiagnostics": [["version": "tok.en", "diagnosticMetaData": meta.merging(["exceptionType": 1]) { $1 }]],
        ])
        let metrics = try JSONSerialization.data(withJSONObject: [
            "latestApplicationVersion": "42 (skliveABC123)", "metaData": meta, "cpuMetrics": ["cumulativeCPUTime": "1 sec"],
        ])
        let all = (MetricKitReport.diagnosticLines(fromJSON: crash) + MetricKitReport.metricLines(fromJSON: metrics)).joined(separator: "\n")
        for needle in ["skliveABC123", "secretTOKEN", "Ishmael", "\"key\"", "sk-live", "ABCDEF123456", "tok", "arm64"] {
            #expect(!all.contains(needle), "leaked \(needle)")
        }
        // Our own values do pass an exact match.
        let own = try JSONSerialization.data(withJSONObject: [
            "metaData": ["bundleIdentifier": Bundle.main.bundleIdentifier ?? "", "appBuildVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""],
        ])
        #expect(MetricKitReport.metricLines(fromJSON: own).joined().contains(Bundle.main.bundleIdentifier ?? "?"))
    }

    @Test func aggregateOutputNeverExceedsTheCap() throws {
        let one = try JSONSerialization.jsonObject(with: try framesPayload(count: 2900)) as! [String: Any]
        let item = (one["crashDiagnostics"] as! [Any])[0]
        let payload = try JSONSerialization.data(withJSONObject: ["crashDiagnostics": [item, item, item]])
        let lines = MetricKitReport.diagnosticLines(fromJSON: payload)
        #expect(!lines.isEmpty)
        #expect(lines.reduce(0) { $0 + $1.utf8.count } <= MetricKitReport.maxTotalBytes)
    }

    @Test func theCallbackEntryPointsAcceptEmptyPayloadLists() async {
        // MXMetricPayload / MXDiagnosticPayload have no public initializer, so the simulator cannot
        // hand the real callbacks a payload. This drives the real entry points with what the API
        // allows (empty lists) and checks nothing is queued and nothing crashes.
        let f = Fixture()
        let uploader = f.uploader()
        let reporter = MetricKitReporter(uploader: uploader, now: { f.clock.now })
        reporter.didReceive([MXMetricPayload]())
        reporter.didReceive([MXDiagnosticPayload]())
        #expect(await uploader.pendingCount(.crash) == 0)
        #expect(await uploader.pendingCount(.metrics) == 0)
    }

    @Test func launchLineNamesBuildVersionAndColdness() {
        #expect(MetricKitReport.launchLine(build: "123", version: "1.4", cold: true) == "launch build=123 version=1.4 cold=true")
    }
}

@Suite("MetricKit upload")
struct MetricKitUploadTests {
    @Test func reportsAndHeartbeatQueuedBeforeTheFirstFlushAreSentOnceTheFlagAllows() async {
        let f = Fixture()
        let uploader = f.uploader()
        let reporter = MetricKitReporter(uploader: uploader, now: { f.clock.now })
        await reporter.ingest(diagnosticJSON: crashFixture).value
        await reporter.ingest(metricJSON: metricsFixture).value
        await uploader.submit(["launch build=9 version=1.0 cold=true"], kind: .log, at: f.clock.now, epoch: uploader.epoch)
        await uploader.flush(.foreground)
        let posts = await f.server.posts
        #expect(posts.first { $0.kind == "crash" }?.texts.count == 2)
        #expect(posts.first { $0.kind == "metrics" }?.texts.count == 1)
        #expect(posts.first { $0.kind == "log" }?.texts.contains("launch build=9 version=1.0 cold=true") == true)
    }

    @Test func nothingIsSentWhenTheServerFlagIsOff() async {
        let f = Fixture()
        await f.server.set(flag: false)
        let uploader = f.uploader()
        let reporter = MetricKitReporter(uploader: uploader, now: { f.clock.now })
        await reporter.ingest(diagnosticJSON: crashFixture).value
        await reporter.ingest(metricJSON: metricsFixture).value
        await uploader.submit(["launch build=9 version=1.0 cold=true"], kind: .log, at: f.clock.now, epoch: uploader.epoch)
        await uploader.flush(.foreground)
        #expect(await f.server.attempts == 0)
        #expect(await uploader.pendingCount(.crash) == 0)
        #expect(await uploader.pendingCount(.metrics) == 0)
        #expect(await uploader.pendingCount(.log) == 0)
    }

    @Test func nothingIsSentWithoutAnAccount() async {
        let f = Fixture()
        let uploader = f.uploader(account: nil)
        await uploader.submit(["launch build=9 version=1.0 cold=true"], kind: .log, at: f.clock.now, epoch: uploader.epoch)
        await uploader.flush(.foreground)
        #expect(await f.server.meCalls == 0)
        #expect(await f.server.attempts == 0)
        #expect(await uploader.pendingCount(.log) == 0)
    }

    @Test func aSecondAccountDoesNotGetTheFirstOnesReports() async {
        let f = Fixture()
        let uploader = f.uploader()
        await uploader.flush(.foreground)
        await uploader.submit(["crash line"], kind: .crash, at: f.clock.now, epoch: uploader.epoch)
        await uploader.accountChanged()
        #expect(await uploader.pendingCount(.crash) == 0)
    }

    @Test func submissionsAfterTheFlagIsKnownOffAreDropped() async {
        let f = Fixture()
        await f.server.set(flag: false)
        let uploader = f.uploader()
        await uploader.flush(.foreground)      // learns the flag is off
        await uploader.submit(["late"], kind: .crash, at: f.clock.now, epoch: uploader.epoch)
        #expect(await uploader.pendingCount(.crash) == 0)
        #expect(await uploader.accepts(kind: .crash, epoch: uploader.epoch) == false)
    }

    @Test func aSubmissionFromBeforeAnAccountChangeIsNotKeptForTheNextAccount() async {
        let f = Fixture()
        let uploader = f.uploader()
        await uploader.flush(.foreground)
        let stale = uploader.epoch
        await uploader.accountChanged()
        await uploader.submit(["old account"], kind: .crash, at: f.clock.now, epoch: stale)
        #expect(await uploader.pendingCount(.crash) == 0)
    }

    @Test func onlyTheFirstBindingKeepsEarlySubmissions() async {
        let f = Fixture()
        let uploader = f.uploader()
        await uploader.accountChanged()                     // before any flush; the binding after it is not "first"
        await uploader.submit(["after change"], kind: .crash, at: f.clock.now, epoch: uploader.epoch)
        await uploader.flush(.foreground)                   // binds the account now
        #expect(await uploader.pendingCount(.crash) == 0)
        #expect(await f.server.posts.contains { $0.kind == "crash" } == false)
    }

    @Test func ingestSkipsFormattingWhenTheQueueIsFull() async {
        let f = Fixture()
        let uploader = f.uploader()
        let big = String(repeating: "x", count: DiagnosticsUploader.maxLineBytes)
        for _ in 0..<(DiagnosticsUploader.maxPendingBytes / DiagnosticsUploader.maxLineBytes) {
            await uploader.submit([big], kind: .crash, at: f.clock.now, epoch: uploader.epoch)
        }
        let before = await uploader.pendingCount(.crash)
        let reporter = MetricKitReporter(uploader: uploader, now: { f.clock.now })
        await reporter.ingest(diagnosticJSON: crashFixture).value
        #expect(await uploader.pendingCount(.crash) == before)
    }
}

/// The on-disk tail of the previous run, sent on the next launch.
@Suite("DiagnosticsUploader previous-run tail")
struct DiagnosticsPreviousRunUploadTests {
    private static let account = "https://a.example\nuser"

    private final class Harness {
        let f = Fixture()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tail-upload-\(UUID().uuidString)")

        deinit { try? FileManager.default.removeItem(at: directory) }

        /// A run that logged `numbers` and then died (no clean exit).
        func deadRun(_ numbers: ClosedRange<Int>, account: String? = account, pid: Int32 = 41) -> DiagnosticsTail {
            let tail = DiagnosticsTail(directory: directory, pid: pid, started: Date(timeIntervalSince1970: 1_000))
            tail.setAccount(account)
            for n in numbers { tail.append(tailEntry(n)) }
            tail.waitUntilWritten()
            return tail
        }

        func launch(pid: Int32 = 42) -> (DiagnosticsTail, DiagnosticsUploader) {
            let tail = DiagnosticsTail(directory: directory, pid: pid, started: Date(timeIntervalSince1970: 2_000))
            tail.setAccount(account)
            let clock = f.clock
            let uploader = DiagnosticsUploader(
                credentials: {
                    DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: account)
                },
                transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: StubLogs(entries: []),
                tail: tail, now: { clock.now }, appVersion: "1.0", build: "9")
            return (tail, uploader)
        }

        /// The message numbers in the log lines sent so far (headers left out).
        func sentNumbers() async -> [String] {
            await sentLogLines().filter { !$0.contains("previous-run") }.map { String($0.suffix(5)) }
        }

        func sentLogLines() async -> [String] {
            await f.server.posts.filter { $0.kind == "log" }.flatMap(\.texts)
        }
    }

    @Test func unsentLinesOfTheDeadRunAreSentOnce() async throws {
        let h = Harness()
        _ = h.deadRun(1...3)
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        await uploader.flush(.periodic)

        let lines = await h.sentLogLines()
        #expect(lines.count == 4)
        let header = try #require(lines.first)
        #expect(header.contains("previous-run tail pid=41 lastTs="))
        #expect(header.hasSuffix("cleanExit=false"))
        #expect(lines.dropFirst().map { String($0.suffix(5)) } == ["msg 1", "msg 2", "msg 3"])
        #expect(tail.previousRuns().isEmpty)

        let (_, again) = h.launch(pid: 43)
        await again.flush(.foreground)
        #expect(await h.sentLogLines().count == 4)
    }

    @Test func linesAlreadyUploadedLiveAreNotSentAgain() async {
        let h = Harness()
        let dead = h.deadRun(1...4)
        dead.reserve(run: dead.runID, seq: 1, claims: [1, 2].map(claim))
        dead.acknowledge(run: dead.runID, seq: 1)
        dead.waitUntilWritten()
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        let lines = await h.sentLogLines()
        #expect(lines.dropFirst().map { String($0.suffix(5)) } == ["msg 3", "msg 4"])
    }

    @Test func aRejectedSendKeepsTheLinesForTheNextLaunch() async {
        let h = Harness()
        _ = h.deadRun(1...2)
        await h.f.server.set(postStatuses: [500])
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(tail.previousRuns().first?.unsent.count == 2)
    }

    @Test func nothingIsSentWithUploadOffAndTheTailIsDropped() async {
        let h = Harness()
        _ = h.deadRun(1...3)
        await h.f.server.set(flag: false)
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(await h.f.server.attempts == 0)
        #expect(tail.previousRuns().isEmpty)
    }

    @Test func anotherAccountsTailIsDroppedUnsent() async {
        let h = Harness()
        _ = h.deadRun(1...3, account: "https://a.example\nsomeone-else")
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(await h.sentLogLines().isEmpty)
        #expect(tail.previousRuns().isEmpty)
    }

    @Test func pageWordsFromPositionTraceNeverLeaveTheDevice() async {
        let h = Harness()
        let dead = h.deadRun(1...1)
        let message = #"turn src=tap-next from.top="Call me Ishmael" to.top="Some years ago" app=active"#
        dead.append(.init(date: tailEntry(2).date, level: .notice, category: "PositionTrace", message: message))
        dead.append(.init(date: tailEntry(3).date, level: .notice, category: "PositionTrace",
                          message: #"snap ev=open top="never mind how"#))
        dead.waitUntilWritten()
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        let sent = await h.sentLogLines().joined(separator: "\n")
        #expect(sent.contains(#"from.top="‹text›" to.top="‹text›" app=active"#))
        #expect(sent.contains(#"snap ev=open top="‹text›""#))
        for word in ["Ishmael", "years", "never mind"] { #expect(!sent.contains(word)) }
    }

    /// The clock was ahead while account A logged, then set back before B signed in.
    @Test func theAccountBoundaryHoldsWhateverTheClockSays() async {
        let h = Harness()
        let dead = h.deadRun(1...3)
        dead.append(.init(date: Date(timeIntervalSince1970: 9_000_000_000), level: .info, category: "Test", message: "msg A"))
        dead.discardAll()
        dead.append(tailEntry(4))
        dead.waitUntilWritten()
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(await h.sentNumbers() == ["msg 4"])
    }

    @Test func aRunThatSawUploadOffIsNeverSentLater() async {
        let h = Harness()
        let dead = h.deadRun(1...2)
        dead.optOut()
        dead.append(tailEntry(3))
        dead.waitUntilWritten()
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(await h.f.server.attempts == 0)
        #expect(tail.previousRuns().isEmpty)
    }

    @Test func theFlagReadOffMarksTheCurrentRun() async {
        let h = Harness()
        await h.f.server.set(flag: false)
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        tail.append(tailEntry(1))
        tail.waitUntilWritten()
        let next = DiagnosticsTail(directory: h.directory, pid: 43, started: Date(timeIntervalSince1970: 3_000))
        #expect(next.previousRuns().isEmpty)
    }

    @Test func aRetryOfAnEarlierRunAsksTheServerAgainFirst() async {
        let h = Harness()
        _ = h.deadRun(1...2)
        await h.f.server.set(postStatuses: [500])
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        await h.f.server.set(flag: false)      // revoked, well inside the hour the answer is cached
        h.f.clock.advance(120)
        await uploader.flush(.periodic)
        #expect(await h.f.server.meCalls == 2)
        #expect(await h.f.server.attempts == 1)
    }

    /// The server took the batch and the process was killed before reading the answer: the
    /// stub's 500 stands for the lost answer.
    @Test func anUnansweredBatchIsResentUnderItsNumberAfterARelaunch() async throws {
        let h = Harness()
        _ = h.deadRun(1...2)
        await h.f.server.set(postStatuses: [500])
        let (first, uploader) = h.launch()
        await uploader.flush(.foreground)
        let seq = try #require(first.previousRuns().first?.reserved.first?.seq)

        let (_, again) = h.launch(pid: 43)
        await again.flush(.foreground)
        let posts = await h.f.server.posts.filter { $0.kind == "log" }
        #expect(posts.map(\.seq) == [seq])
        #expect(await h.sentNumbers() == ["msg 1", "msg 2"])
    }

    @Test func aLiveBatchKilledBeforeTheAnswerKeepsItsNumber() async {
        let h = Harness()
        let dead = h.deadRun(1...3)
        dead.reserve(run: dead.runID, seq: 7, claims: [1, 2].map(claim))
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        let posts = await h.f.server.posts.filter { $0.kind == "log" }
        #expect(posts.first?.seq == 7)
        #expect(posts.first?.texts.dropFirst().map { String($0.suffix(5)) } == ["msg 1", "msg 2"])
        #expect(posts.count == 2)
        #expect(posts.last?.seq != 7)
    }

    @Test(arguments: [400, 413, 422])
    func aRefusedBatchStaysInTheTail(status: Int) async {
        let h = Harness()
        _ = h.deadRun(1...2)
        await h.f.server.set(postStatuses: [status])
        let (tail, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(tail.previousRuns().first?.unsent.count == 2)

        let (_, again) = h.launch(pid: 43)
        await again.flush(.foreground)
        #expect(await h.sentNumbers() == ["msg 1", "msg 2"])
    }

    @Test func aReplayedLineStaysWithinTheServersLineLimit() async {
        let h = Harness()
        let dead = h.deadRun(1...1)
        let long = DiagnosticsLogEntry(date: tailEntry(2).date, level: .info, category: "Test",
                                       message: String(repeating: "a\n", count: 3_000))
        dead.append(long)
        // Reserved but unanswered: it goes out through the replay queue, not `enqueue`.
        dead.reserve(run: dead.runID, seq: 7, claims: [.init(
            id: nil, date: long.date, text: DiagnosticsUploadFilter.text(for: long) ?? "")])
        dead.waitUntilWritten()
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        let lines = await h.sentLogLines()
        #expect(await h.f.server.posts.first?.seq == 7)
        #expect(lines.contains { $0.utf8.count > 4_000 })
        #expect(lines.allSatisfy { $0.utf8.count <= DiagnosticsUploader.maxLineBytes })
    }

    /// The older copy of a text rolled out of the tail; accepting it must not retire the newer.
    @Test func aLaterLineWithTheSameTextIsNotRetiredByTheEarlierOne() async {
        let h = Harness()
        let dead = h.deadRun(1...1)
        let later = DiagnosticsLogEntry(date: tailEntry(2).date.addingTimeInterval(0.3), level: .info,
                                        category: "Test", message: "msg 2")
        dead.append(later)
        dead.reserve(run: dead.runID, seq: 1, claims: [claim(1), claim(2)])
        dead.acknowledge(run: dead.runID, seq: 1)
        dead.waitUntilWritten()
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(await h.sentNumbers() == ["msg 2"])
    }

    /// The live source returned only the newer of two lines (its read is capped).
    @Test func acceptingANewerLineLeavesAnOlderUnsentOne() async {
        let h = Harness()
        let dead = h.deadRun(1...2)
        dead.reserve(run: dead.runID, seq: 1, claims: [claim(2)])
        dead.acknowledge(run: dead.runID, seq: 1)
        dead.waitUntilWritten()
        let (_, uploader) = h.launch()
        await uploader.flush(.foreground)
        #expect(await h.sentNumbers() == ["msg 1"])
    }
}

/// What the live upload claims for `tailEntry(n)`: the OS log's copy, stamped a moment later.
private func claim(_ n: Int) -> DiagnosticsTail.Claim {
    .init(id: nil, date: tailEntry(n).date.addingTimeInterval(0.001),
          text: DiagnosticsUploadFilter.text(for: tailEntry(n)) ?? "")
}

private func tailEntry(_ n: Int) -> DiagnosticsLogEntry {
    DiagnosticsLogEntry(date: Date(timeIntervalSince1970: 1_000 + Double(n)), level: .info,
                        category: "Test", message: "msg \(n)")
}
