// Task 0188 — the diagnostics uploader against a stubbed transport: flag off, cursor,
// batching, the 2 MB cap, retry and backoff.

import Foundation
import Testing
@testable import Shpindle

private actor StubServer: ShpindexHTTPTransport {
    struct Posted { let kind: String; let seq: Int; let deviceID: String; let texts: [String] }
    var diagnosticsUpload = true
    var meStatus = 200
    var postStatuses: [Int] = []          // consumed in order; empty = 200
    var retryAfter: String?
    private(set) var meCalls = 0
    private(set) var posts: [Posted] = []
    private(set) var attempts = 0

    func set(flag: Bool) { diagnosticsUpload = flag }
    func set(meStatus: Int) { self.meStatus = meStatus }
    func set(postStatuses: [Int], retryAfter: String? = nil) { self.postStatuses = postStatuses; self.retryAfter = retryAfter }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        if request.url.path == "/v1/me" {
            meCalls += 1
            return .init(statusCode: meStatus, body: Data(#"{"diagnostics_upload":\#(diagnosticsUpload)}"#.utf8))
        }
        attempts += 1
        let status = postStatuses.isEmpty ? 200 : postStatuses.removeFirst()
        if status != 200 {
            return .init(statusCode: status, headers: retryAfter.map { ["Retry-After": $0] } ?? [:])
        }
        let json = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any] ?? [:]
        let lines = (json["lines"] as? [[String: String]] ?? []).map { $0["text"] ?? "" }
        posts.append(.init(kind: json["kind"] as? String ?? "", seq: json["batch_seq"] as? Int ?? -1,
                           deviceID: json["device_id"] as? String ?? "", texts: lines))
        return .init(statusCode: 200, body: Data(#"{"accepted":1,"duplicate":false}"#.utf8))
    }
}

private struct StubLogs: DiagnosticsLogSource {
    let entries: [DiagnosticsLogEntry]
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        entries.filter { entry in since.map { entry.date >= $0 } ?? true }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private func entry(_ n: Int, _ message: String = "msg") -> DiagnosticsLogEntry {
    .init(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(n)), level: .info, category: "Test", message: "\(message) \(n)")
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
        final class Box: @unchecked Sendable { var key = "A" }
        let box = Box()
        let clock = f.clock
        let uploader = DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: box.key) },
            transport: f.server, defaults: f.defaults, perf: f.buffer, logSource: nil, now: { clock.now })
        await f.server.set(postStatuses: [500])
        f.buffer.append(sample())
        await uploader.flush(.foreground)
        #expect(await uploader.inflight(.perf) != nil)
        box.key = "B"
        f.clock.advance(3600)
        await uploader.flush(.accountChanged)
        let posts = await f.server.posts
        #expect(posts.isEmpty)        // A's line was not sent to B
        #expect(await uploader.inflight(.perf) == nil)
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

    @Test func turningCaptureOffDropsWhatWasHeld() {
        let buffer = PerformanceUploadBuffer()
        buffer.setCapturing(true)
        buffer.append(sample())
        buffer.setCapturing(false)
        buffer.setCapturing(true)
        #expect(buffer.drain().isEmpty)
    }
}
