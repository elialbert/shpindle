// Task 0190 — "Report a problem": the report sender against a stubbed transport.

import Foundation
import Testing
@testable import Shpindle

private actor ReportServer: ShpindexHTTPTransport {
    struct Posted { let kind: String; let seq: Int; let build: String; let texts: [String]; let bytes: Int; let auth: String? }
    var flag = true
    var offline = false
    var postStatus = 200
    var meStatus = 200
    private(set) var posts: [Posted] = []
    private(set) var attempts = 0

    func set(flag: Bool) { self.flag = flag }
    func set(offline: Bool) { self.offline = offline }
    func set(postStatus: Int) { self.postStatus = postStatus }
    func set(meStatus: Int) { self.meStatus = meStatus }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        if offline { throw URLError(.notConnectedToInternet) }
        if request.url.path == "/v1/me" {
            if meStatus != 200 { return .init(statusCode: meStatus) }
            return .init(statusCode: 200, body: Data(#"{"diagnostics_upload":\#(flag)}"#.utf8))
        }
        attempts += 1
        guard postStatus == 200 else { return .init(statusCode: postStatus) }
        let json = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any] ?? [:]
        let lines = (json["lines"] as? [[String: String]] ?? []).map { $0["text"] ?? "" }
        posts.append(.init(kind: json["kind"] as? String ?? "", seq: json["batch_seq"] as? Int ?? -1,
                           build: json["build"] as? String ?? "", texts: lines,
                           bytes: request.body?.count ?? 0, auth: request.headers["Authorization"]))
        return .init(statusCode: 200, body: Data(#"{"accepted":1,"duplicate":false}"#.utf8))
    }
}

private struct Logs: DiagnosticsLogSource {
    let entries: [DiagnosticsLogEntry]
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] { entries }
}

private func logEntry(_ n: Int, _ message: String? = nil, category: String = "Test") -> DiagnosticsLogEntry {
    .init(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(n)), level: .info, category: category,
          message: message ?? "msg \(n)")
}

private final class Env: Sendable {
    let server = ReportServer()
    let suite = "DiagnosticsReportSenderTests.\(UUID().uuidString)"
    let dir = FileManager.default.temporaryDirectory.appending(path: "report-\(UUID().uuidString)", directoryHint: .isDirectory)
    var store: URL { dir.appending(path: "pending.json") }
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    func sender(logs: [DiagnosticsLogEntry] = [], account: String? = "https://a.example\nuser",
                token: String = "tok-A") -> DiagnosticsReportSender {
        let session = account.map { DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: token, accountKey: $0) }
        return DiagnosticsReportSender(
            credentials: { session }, transport: server, defaults: defaults, logSource: Logs(entries: logs),
            storeURL: store, now: { Date(timeIntervalSince1970: 1_800_000_100) }, appVersion: "1.2.3", build: "456")
    }
    deinit { try? FileManager.default.removeItem(at: dir) }
}

private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { waiters.count }
    func wait() async { if isOpen { return }; await withCheckedContinuation { waiters.append($0) } }
    func release() { isOpen = true; waiters.forEach { $0.resume() }; waiters = [] }
}

private let context = ReportContext(entry: "reader", bookID: "book-fp-1", bookTitle: "Moby Dick",
                                    format: "epub", locator: "href=ch1.xhtml progression=0.25")

@Suite struct DiagnosticsReportSenderTests {
    @Test func sendsReportWithNoteBookLocatorBuildDeviceAndLogTail() async throws {
        let env = Env()
        let outcome = await env.sender(logs: (0..<5).map { logEntry($0) })
            .submit(note: "The page flickers", context: context, perf: [])
        #expect(outcome == .sent)
        let posts = await env.server.posts
        #expect(posts.count == 1)
        let post = try #require(posts.first)
        #expect(post.kind == "report")
        #expect(post.build == "456")
        #expect(post.auth == "Bearer tok-A")
        let text = post.texts.joined(separator: "\n")
        #expect(text.contains("note: The page flickers"))
        #expect(text.contains("book: id=book-fp-1"))
        #expect(text.contains("Moby Dick"))
        #expect(text.contains("locator: href=ch1.xhtml progression=0.25"))
        #expect(text.contains("build: 1.2.3 (456)"))
        #expect(text.contains("device: "))
        #expect(post.texts.filter { $0.hasPrefix("log: ") }.count == 5)
    }

    @Test func redactsSecretsInTheNote() async throws {
        let env = Env()
        _ = await env.sender().submit(note: "Authorization: Bearer abc123SECRETabc", context: context, perf: [])
        let text = try #require(await env.server.posts.first).texts.joined(separator: "\n")
        #expect(!text.contains("abc123SECRETabc"))
    }

    @Test func locatorSummaryOmitsQuotedBookText() {
        let fp = DocumentFingerprint(contentSHA256: String(repeating: "c", count: 64), fileByteCount: 4096, format: .epub)
        let locator = Locator.validated(bookFingerprint: fp, href: "ch2.xhtml", progression: 0.5,
                                        textQuote: "SECRET BOOK SENTENCE", textContextBefore: "BEFORE TEXT",
                                        textContextAfter: "AFTER TEXT")!
        let summary = ReportContext.locatorSummary(locator)
        #expect(summary.contains("ch2.xhtml"))
        #expect(!summary.contains("SECRET"))
        #expect(!summary.contains("BEFORE"))
        #expect(!summary.contains("AFTER"))
    }

    @Test func capsLogTailAndBatchSize() async throws {
        let env = Env()
        let logs = (0..<1000).map { logEntry($0, String(repeating: "x", count: 900)) }
        _ = await env.sender(logs: logs).submit(note: "n", context: context, perf: [])
        let post = try #require(await env.server.posts.first)
        #expect(post.bytes <= 1_000_000)
        #expect(post.texts.count <= 5000)
        #expect(post.texts.filter { $0.hasPrefix("log: ") }.count <= 300)
    }

    @Test func notEnabledSendsNothingAndQueuesNothing() async {
        let env = Env()
        await env.server.set(flag: false)
        let sender = env.sender()
        let outcome = await sender.submit(note: "hi", context: context, perf: [])
        #expect(outcome == .notEnabled)
        #expect(await env.server.attempts == 0)
        #expect(await sender.pendingCount == 0)
    }

    @Test func signedOutIsReported() async {
        let env = Env()
        #expect(await env.sender(account: nil).submit(note: "hi", context: context, perf: []) == .signedOut)
    }

    @Test func offlineQueuesThenRetrySendsAndClears() async throws {
        let env = Env()
        await env.server.set(offline: true)
        let sender = env.sender()
        #expect(await sender.submit(note: "later", context: context, perf: []) == .queued)
        #expect(await sender.pendingCount == 1)
        await env.server.set(offline: false)
        await sender.retryPending()
        #expect(await sender.pendingCount == 0)
        let post = try #require(await env.server.posts.first)
        #expect(post.texts.joined().contains("note: later"))
    }

    @Test func queuedReportSurvivesRelaunch() async {
        let env = Env()
        await env.server.set(offline: true)
        _ = await env.sender().submit(note: "later", context: context, perf: [])
        await env.server.set(offline: false)
        let fresh = env.sender()
        await fresh.retryPending()
        #expect(await env.server.posts.count == 1)
    }

    @Test func retryDropsQueuedReportWhenFlagTurnedOff() async {
        let env = Env()
        await env.server.set(offline: true)
        let sender = env.sender()
        _ = await sender.submit(note: "x", context: context, perf: [])
        await env.server.set(offline: false)
        await env.server.set(flag: false)
        await sender.retryPending()
        #expect(await sender.pendingCount == 0)
        #expect(await env.server.attempts == 0)
    }

    @Test func retryNeverSendsAnotherAccountsReport() async {
        let env = Env()
        await env.server.set(offline: true)
        _ = await env.sender(account: "https://a.example\nalice", token: "tok-alice")
            .submit(note: "alice's", context: context, perf: [])
        await env.server.set(offline: false)
        let bob = env.sender(account: "https://a.example\nbob", token: "tok-bob")
        await bob.retryPending()
        #expect(await env.server.attempts == 0)
    }

    @Test func rejectedReportIsAClearFailureNotQueued() async {
        let env = Env()
        await env.server.set(postStatus: 422)
        let sender = env.sender()
        let outcome = await sender.submit(note: "x", context: context, perf: [])
        guard case .failed(let message) = outcome else { Issue.record("expected failed, got \(outcome)"); return }
        #expect(message.contains("422"))
        #expect(await sender.pendingCount == 0)
    }

    @Test func forbiddenOnMeIsNotEnabledAndNothingQueues() async {
        let env = Env()
        await env.server.set(meStatus: 403)
        let sender = env.sender()
        #expect(await sender.submit(note: "x", context: context, perf: []) == .notEnabled)
        #expect(await sender.pendingCount == 0)
    }

    @Test func unauthorizedOnPostIsASignInErrorNotQueued() async {
        let env = Env()
        await env.server.set(postStatus: 401)
        let sender = env.sender()
        let outcome = await sender.submit(note: "x", context: context, perf: [])
        guard case .failed(let message) = outcome else { Issue.record("expected failed, got \(outcome)"); return }
        #expect(message.contains("sign-in"))
        #expect(await sender.pendingCount == 0)
    }

    @Test func retryDropsQueueWhenMeIsForbidden() async {
        let env = Env()
        await env.server.set(offline: true)
        let sender = env.sender()
        _ = await sender.submit(note: "x", context: context, perf: [])
        await env.server.set(offline: false)
        await env.server.set(meStatus: 403)
        await sender.retryPending()
        #expect(await sender.pendingCount == 0)
        #expect(await env.server.attempts == 0)
    }

    @Test func accountChangeBeforeCredentialsResolveStopsTheSend() async {
        let env = Env()
        let gate = Gate()
        let session = DiagnosticsUploadSession(server: URL(string: "https://a.example")!, token: "t", accountKey: "k")
        let sender = DiagnosticsReportSender(
            credentials: { await gate.wait(); return session }, transport: env.server, defaults: env.defaults,
            logSource: Logs(entries: []), storeURL: env.store, appVersion: "1", build: "1")
        let task = Task { await sender.submit(note: "x", context: context, perf: []) }
        while await gate.waiting == 0 { await Task.yield() }
        await sender.accountChanged()
        await gate.release()
        #expect(await task.value == .signedOut)
        #expect(await env.server.attempts == 0)
        #expect(await sender.pendingCount == 0)
    }

    @Test func oversizedBookTitleAndLocatorStayWithinTheLineLimit() async throws {
        let env = Env()
        let big = ReportContext(entry: "reader", bookID: "id", bookTitle: String(repeating: "T", count: 9000),
                                format: "epub", locator: "cfi=" + String(repeating: "c", count: 9000))
        #expect(await env.sender().submit(note: "x", context: big, perf: []) == .sent)
        let post = try #require(await env.server.posts.first)
        #expect(post.texts.allSatisfy { $0.utf8.count <= DiagnosticsUploader.maxLineBytes })
    }

    @Test func serverErrorQueues() async {
        let env = Env()
        await env.server.set(postStatus: 503)
        let sender = env.sender()
        #expect(await sender.submit(note: "x", context: context, perf: []) == .queued)
    }

    @Test func batchSeqIncreasesAcrossReports() async throws {
        let env = Env()
        let sender = env.sender()
        _ = await sender.submit(note: "one", context: context, perf: [])
        _ = await sender.submit(note: "two", context: context, perf: [])
        let seqs = await env.server.posts.map(\.seq)
        #expect(seqs.count == 2)
        #expect(seqs[1] > seqs[0])
    }

    @Test func chunksRespectByteBudgetAndLosesNothing() {
        let text = String(repeating: "héllo wörld 🙂 ", count: 400)
        let parts = DiagnosticsReportSender.chunks(of: text, bytes: 500)
        #expect(parts.allSatisfy { $0.utf8.count <= 500 })
        #expect(parts.joined() == text)
    }
}

@MainActor @Suite struct ReportProblemModelTests {
    private func model(_ outcome: ReportOutcome, counter: Counter = Counter()) -> ReportProblemModel {
        ReportProblemModel(context: context) { _, _ in counter.n += 1; return outcome }
    }
    @MainActor final class Counter { var n = 0 }

    @Test func emptyNoteCannotSend() {
        let m = model(.sent)
        m.note = "   \n"
        #expect(!m.canSend)
        m.note = "hi"
        #expect(m.canSend)
    }

    @Test func sendFinishesWithOutcome() async {
        let m = model(.sent)
        m.note = "hi"
        await m.send()
        #expect(m.phase == .finished(.sent))
        #expect(m.isDone)
    }

    @Test func failedCanTryAgain() async {
        let m = model(.failed("nope"))
        m.note = "hi"
        await m.send()
        #expect(!m.isDone)
        m.tryAgain()
        #expect(m.phase == .editing)
        #expect(m.note == "hi")
    }

    @Test func tryAgainOnlyForFailures() async {
        for (outcome, expected) in [(ReportOutcome.failed("x"), true), (.notEnabled, false), (.signedOut, false), (.sent, false)] {
            let m = model(outcome)
            m.note = "hi"
            await m.send()
            #expect(m.canTryAgain == expected)
        }
    }

    @Test func secondSendAfterFinishDoesNothing() async {
        let counter = Counter()
        let m = model(.sent, counter: counter)
        m.note = "hi"
        await m.send()
        await m.send()
        #expect(counter.n == 1)
    }
}
