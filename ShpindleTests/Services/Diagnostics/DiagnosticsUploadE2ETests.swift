// Purpose: Task 0188 — the diagnostics uploader against the real dev Shpindex.
// Runs only when the test runner gets credentials through the environment
// (TEST_RUNNER_SHPINDEX_URL, TEST_RUNNER_E2E_A_TOKEN, TEST_RUNNER_E2E_B_TOKEN); CI has none
// and skips. e2e-a is allow-listed for diagnostics on dev, e2e-b is not.
// Never put credentials in the repo.

import Foundation
import Testing
@testable import Shpindle

private enum Env {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var aToken: String? { env["E2E_A_TOKEN"] }
    static var bToken: String? { env["E2E_B_TOKEN"] }
    static var available: Bool { url != nil && [aToken, bToken].allSatisfy { !($0 ?? "").isEmpty } }
}

/// Wraps the real session and records (method, path, status) of each call.
private actor Recording: ShpindexHTTPTransport {
    struct Call: Equatable { let method: String; let path: String; let status: Int; let body: String }
    private let inner = URLSessionShpindexTransport()
    private(set) var calls: [Call] = []

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        let response = try await inner.send(request)
        calls.append(.init(method: request.method, path: request.url.path, status: response.statusCode,
                           body: String(decoding: response.body, as: UTF8.self)))
        return response
    }
}

private struct OneLog: DiagnosticsLogSource {
    let marker: String
    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        [.init(date: Date(), level: .info, category: "E2E", message: marker)]
    }
}

private func uploader(token: String, transport: Recording, buffer: PerformanceUploadBuffer, marker: String) -> DiagnosticsUploader {
    let server = Env.url!
    return DiagnosticsUploader(
        credentials: { DiagnosticsUploadSession(server: server, token: token, accountKey: "e2e") },
        transport: transport, defaults: UserDefaults(suiteName: "DiagnosticsE2E.\(UUID().uuidString)")!,
        perf: buffer, logSource: OneLog(marker: marker), appVersion: "e2e", build: "0")
}

@Suite("DiagnosticsUpload e2e", .enabled(if: Env.available, "needs TEST_RUNNER_SHPINDEX_URL and e2e tokens"))
struct DiagnosticsUploadE2ETests {
    @Test func allowListedUserUploadsPerfAndLogRows() async throws {
        let transport = Recording()
        let buffer = PerformanceUploadBuffer()
        let marker = "0188-e2e-\(UUID().uuidString.prefix(8))"
        let up = uploader(token: Env.aToken!, transport: transport, buffer: buffer, marker: marker)
        await up.flush(.foreground)                      // reads the flag, turns capture on
        buffer.append(.init(operation: .tapForward, bookBytes: nil, chapters: nil, completed: true,
                            totalMs: 5, mainCPUMs: 1, phasesMs: ["e2e": 1]))
        await up.flush(.periodic)
        let calls = await transport.calls
        #expect(calls.first?.path == "/v1/me")
        #expect(calls.first?.body.contains("\"diagnostics_upload\":true") == true)
        let posts = calls.filter { $0.method == "POST" && $0.path == "/v1/diagnostics" }
        #expect(posts.count >= 2)
        #expect(posts.allSatisfy { $0.status == 200 && $0.body.contains("\"duplicate\":false") })
        #expect(await up.inflight(.perf) == nil)
        print("0188-e2e marker \(marker)")
    }

    /// Task 0254: the server takes the lines of a run that died, with their original times.
    @Test func previousRunTailIsAccepted() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-tail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = "0254-e2e-\(UUID().uuidString.prefix(8))"
        let earlier = Date().addingTimeInterval(-600)
        let dead = DiagnosticsTail(directory: directory, pid: 41, started: earlier)
        dead.setAccount("e2e")
        dead.append(.init(date: earlier, level: .info, category: "E2E", message: marker))
        dead.appendDirect("main-hang start", at: earlier.addingTimeInterval(1))
        dead.waitUntilWritten()

        let transport = Recording()
        let tail = DiagnosticsTail(directory: directory, pid: 42)
        let server = Env.url!, token = Env.aToken!
        let up = DiagnosticsUploader(
            credentials: { DiagnosticsUploadSession(server: server, token: token, accountKey: "e2e") },
            transport: transport, defaults: UserDefaults(suiteName: "DiagnosticsE2E.\(UUID().uuidString)")!,
            perf: PerformanceUploadBuffer(), logSource: nil, tail: tail, appVersion: "e2e", build: "0")
        await up.flush(.foreground)

        let posts = await transport.calls.filter { $0.method == "POST" && $0.path == "/v1/diagnostics" }
        #expect(posts.count == 1)
        #expect(posts.allSatisfy { $0.status == 200 && $0.body.contains("\"duplicate\":false") })
        #expect(tail.previousRuns().isEmpty)
        print("0254-e2e marker \(marker)")
    }

    @Test func userNotOnTheAllowListSendsNothing() async throws {
        let transport = Recording()
        let buffer = PerformanceUploadBuffer()
        let up = uploader(token: Env.bToken!, transport: transport, buffer: buffer, marker: "0188-e2e-b")
        await up.flush(.foreground)
        buffer.append(.init(operation: .tapForward, bookBytes: nil, chapters: nil, completed: true,
                            totalMs: 5, mainCPUMs: 1, phasesMs: [:]))
        await up.flush(.periodic)
        let calls = await transport.calls
        #expect(calls.first?.body.contains("\"diagnostics_upload\":false") == true)
        #expect(calls.contains { $0.path == "/v1/diagnostics" } == false)
        #expect(buffer.isCapturing == false)
    }

    @Test func allowListedUserUploadsCrashMetricsAndLaunchRows() async throws {
        let transport = Recording()
        let buffer = PerformanceUploadBuffer()
        let marker = "0189-e2e-\(UUID().uuidString.prefix(8))"
        let up = uploader(token: Env.aToken!, transport: transport, buffer: buffer, marker: marker)
        let reporter = MetricKitReporter(uploader: up)
        let crash = Data(#"{"timeStampBegin":"2026-12-11 00:00:00","timeStampEnd":"2026-12-12 00:00:00","crashDiagnostics":[{"diagnosticMetaData":{"exceptionType":1,"signal":11}}]}"#.utf8)
        let metrics = Data(#"{"timeStampBegin":"2026-12-11","memoryMetrics":{"peakMemoryUsage":"310000 kB"}}"#.utf8)
        await reporter.ingest(diagnosticJSON: crash).value
        await reporter.ingest(metricJSON: metrics).value
        await up.submit([MetricKitReport.launchLine(build: "0", version: "e2e", cold: true) + " \(marker)"], kind: .log, at: Date(), epoch: up.epoch)
        await up.flush(.foreground)
        let posts = await transport.calls.filter { $0.method == "POST" && $0.path == "/v1/diagnostics" }
        #expect(posts.count >= 3)
        #expect(posts.allSatisfy { $0.status == 200 && $0.body.contains("\"duplicate\":false") })
        print("0189-e2e marker \(marker)")
    }

    @Test func userNotOnTheAllowListSendsNoMetricKitOrLaunchRows() async throws {
        let transport = Recording()
        let up = uploader(token: Env.bToken!, transport: transport, buffer: PerformanceUploadBuffer(), marker: "0189-e2e-b")
        let reporter = MetricKitReporter(uploader: up)
        await reporter.ingest(diagnosticJSON: Data(#"{"crashDiagnostics":[{"a":1}]}"#.utf8)).value
        await up.submit(["launch build=0 version=e2e cold=true"], kind: .log, at: Date(), epoch: up.epoch)
        await up.flush(.foreground)
        #expect(await transport.calls.contains { $0.path == "/v1/diagnostics" } == false)
    }
}
