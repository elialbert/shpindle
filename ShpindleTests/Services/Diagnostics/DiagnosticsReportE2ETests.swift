// Task 0190 — a report against a real Shpindex (the dev server). Runs only when the test
// runner gets credentials through the environment (TEST_RUNNER_SHPINDEX_URL,
// TEST_RUNNER_E2E_A_TOKEN, TEST_RUNNER_E2E_B_TOKEN); CI has none and skips.
// e2e-a is on the diagnostics allow-list, e2e-b is not. Never put credentials in the repo.

import Foundation
import Testing
@testable import Shpindle

private enum E2EEnv {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var aToken: String? { env["E2E_A_TOKEN"] }
    static var bToken: String? { env["E2E_B_TOKEN"] }
    static var available: Bool { url != nil && [aToken, bToken].allSatisfy { !($0 ?? "").isEmpty } }
}

@Suite("Report a problem — e2e against dev Shpindex", .serialized,
       .enabled(if: E2EEnv.available, "needs e2e credentials in the environment"))
struct DiagnosticsReportE2ETests {
    private func sender(token: String, account: String) -> DiagnosticsReportSender {
        let session = DiagnosticsUploadSession(server: E2EEnv.url!, token: token, accountKey: account)
        let dir = FileManager.default.temporaryDirectory.appending(path: "report-e2e-\(UUID().uuidString)")
        return DiagnosticsReportSender(
            credentials: { session }, transport: URLSessionShpindexTransport(),
            defaults: UserDefaults(suiteName: "DiagnosticsReportE2E.\(UUID().uuidString)")!,
            logSource: OSLogDiagnosticsSource(), storeURL: dir.appending(path: "pending.json"))
    }

    private let context = ReportContext(entry: "settings-e2e", bookID: "e2e-book-fp", bookTitle: "E2E Test Book",
                                        format: "epub", locator: "href=ch1.xhtml progression=0.2500")

    @Test func allowListedUserReportLands() async throws {
        let marker = "e2e-report-\(UUID().uuidString.prefix(8))"
        let outcome = await sender(token: E2EEnv.aToken!, account: "e2e-a")
            .submit(note: "0190 e2e \(marker)", context: context, perf: [])
        #expect(outcome == .sent)

        // Read it back through the user's own feed, the same endpoint the dump script uses.
        let transport = URLSessionShpindexTransport()
        let request = ShpindexHTTPRequest(
            method: "GET", url: E2EEnv.url!.appending(path: "/v1/diagnostics").appending(queryItems: [
                .init(name: "kind", value: "report"), .init(name: "limit", value: "500")]),
            headers: ["Authorization": "Bearer \(E2EEnv.aToken!)", "Accept": "application/json"])
        let response = try await transport.send(request)
        #expect(response.statusCode == 200)
        let body = String(decoding: response.body, as: UTF8.self)
        #expect(body.contains(marker))
        #expect(body.contains("E2E Test Book"))
        #expect(body.contains("e2e-book-fp"))
        #expect(body.contains("href=ch1.xhtml"))
    }

    @Test func notAllowListedUserSeesNotEnabledAndUploadsNothing() async throws {
        let outcome = await sender(token: E2EEnv.bToken!, account: "e2e-b")
            .submit(note: "0190 e2e must not land", context: context, perf: [])
        #expect(outcome == .notEnabled)
    }
}
