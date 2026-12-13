// Purpose: Task 0190 — "Report a problem": sends one `kind:"report"` diagnostics batch
// (the user's note, book id/title, locator, build, device and the last ~500 log and
// performance lines) to Shpindex (`POST /v1/diagnostics`, spec §25).
//
// Key decisions:
// - A separate actor beside `DiagnosticsUploader` (0188), over the same transport and
//   `diagnostics.deviceID`, so the shared uploader stays untouched. A report is one-shot and
//   user-initiated, so it does not use the uploader's in-memory per-kind queue: an offline
//   report is kept in a small file (3 at most, oldest dropped) and retried by `retryPending()`
//   (foreground timer, background flush), surviving an app kill.
// - Never upload against the flag. Every send first reads `GET /v1/me`; `diagnostics_upload`
//   false (or a 403 on the post) is `.notEnabled`: nothing is sent and nothing is queued, and a
//   queued report whose flag has turned false is dropped at retry. A user tap does not override
//   the server's allow-list.
// - Offline or a server hiccup (network error, 429, 5xx) queues. A rejection a retry cannot fix
//   (400/413/422) is a clear error, never queued. A report is tied to the account that wrote it
//   and is only ever sent with that account's token.
// - `batch_seq` is chosen when the report is made and stored with it, so a retry after a lost
//   response is a harmless duplicate (§25 keys on user, device, kind, batch_seq).
// - Privacy: the note passes the redactor; the locator is built field by field (href,
//   progression, page, offset: never the quote / context text); logs pass the same
//   `DiagnosticsUploadFilter` as 0188 (no book text). Lines are bounded by escaped bytes.
// - Everything runs in this actor (JSON, OSLog read, file, network): nothing on the main thread.
//
// @coordinates-with: DiagnosticsUploader.swift, DiagnosticsUploadController.swift,
//   ReportProblemSheet.swift, ShpindexSyncCoordinator+Diagnostics.swift

import Foundation

/// What the report says about where the user was. Built on the main actor from the open book.
struct ReportContext: Sendable, Equatable {
    /// "reader" or "settings".
    var entry: String
    var bookID: String?
    var bookTitle: String?
    var format: String?
    /// `Locator` fields without any book text; see `ReportContext.locatorSummary`.
    var locator: String?

    static let settings = ReportContext(entry: "settings")

    /// href, progression, page and offsets only. The locator's quote and context strings are
    /// book text and never leave the device.
    static func locatorSummary(_ locator: Locator) -> String {
        var parts: [String] = []
        if let href = locator.href { parts.append("href=\(href)") }
        if let p = locator.progression { parts.append("progression=\(String(format: "%.4f", p))") }
        if let t = locator.totalProgression { parts.append("total=\(String(format: "%.4f", t))") }
        if let page = locator.page { parts.append("page=\(page)") }
        if let offset = locator.charOffsetUTF16 { parts.append("offset=\(offset)") }
        if let cfi = locator.cfi { parts.append("cfi=\(cfi)") }
        return parts.joined(separator: " ")
    }
}

/// How a report ended, for the sheet.
enum ReportOutcome: Sendable, Equatable {
    case sent
    /// Saved on the device; sent when the server can be reached.
    case queued
    /// The server does not accept reports from this account.
    case notEnabled
    case signedOut
    case failed(String)

    var message: String {
        switch self {
        case .sent: return "Sent"
        case .queued: return "Saved. It will be sent when Shpindle can reach the server."
        case .notEnabled: return "Reporting is not enabled for this account."
        case .signedOut: return "Sign in to Shpindex to send a report."
        case .failed(let reason): return reason
        }
    }
}

actor DiagnosticsReportSender {
    static let maxNoteBytes = 8000
    static let noteChunkBytes = 3000
    static let maxLogLines = 300
    static let maxPerfLines = 200
    static let maxBatchBytes = 600 * 1024
    static let maxPending = 3
    static let seqKey = "diagnostics.seq.report"

    struct WireLine: Codable, Sendable, Equatable {
        let ts: String
        let text: String
    }

    struct Pending: Codable, Sendable, Equatable {
        let id: UUID
        let accountKey: String
        let seq: Int
        let lines: [WireLine]
    }

    private let credentials: @Sendable () async -> DiagnosticsUploadSession?
    private let transport: any ShpindexHTTPTransport
    private let defaults: UserDefaults
    private let logSource: DiagnosticsLogSource?
    private let storeURL: URL
    private let now: @Sendable () -> Date
    private let appVersion: String
    private let build: String

    private var pending: [Pending] = []
    private var pendingLoaded = false
    private var retrying = false
    /// Bumped when the account changes; work that began under an older value stops.
    private var generation = 0

    init(
        credentials: @escaping @Sendable () async -> DiagnosticsUploadSession?,
        transport: any ShpindexHTTPTransport,
        defaults: UserDefaults = .standard,
        logSource: DiagnosticsLogSource? = OSLogDiagnosticsSource(),
        storeURL: URL = DiagnosticsReportSender.defaultStoreURL,
        now: @escaping @Sendable () -> Date = { Date() },
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    ) {
        self.credentials = credentials
        self.transport = transport
        self.defaults = defaults
        self.logSource = logSource
        self.storeURL = storeURL
        self.now = now
        self.appVersion = appVersion
        self.build = build
    }

    static var defaultStoreURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "Diagnostics", directoryHint: .isDirectory)
            .appending(path: "pending-reports.json")
    }

    var pendingCount: Int {
        loadPendingIfNeeded()
        return pending.count
    }

    // MARK: - Submit

    /// Fences in-flight sends and retries: nothing started before this posts or queues after it.
    func accountChanged() { generation += 1 }

    func submit(note: String, context: ReportContext, perf: [ReaderPerformance.Sample]) async -> ReportOutcome {
        let started = generation
        guard let session = await credentials(), started == generation else { return .signedOut }
        let allowed: Bool
        do {
            allowed = try await readFlag(session)
        } catch let error as ShpindexSyncError where Self.isAuthRejection(error) {
            return .failed(Self.signInMessage)
        } catch {
            // Cannot tell: the flag is checked again before this is ever sent.
            guard started == generation else { return .signedOut }
            let report = await makeReport(note: note, context: context, perf: perf, session: session)
            guard started == generation else { return .signedOut }
            return await enqueue(report)
        }
        guard allowed, started == generation else { return started == generation ? .notEnabled : .signedOut }
        let report = await makeReport(note: note, context: context, perf: perf, session: session)
        guard started == generation else { return .signedOut }
        switch await post(report, session: session) {
        case .unauthorized: return .failed(Self.signInMessage)
        case .sent: return .sent
        case .notEnabled: return .notEnabled
        case .rejected(let status): return .failed("The server rejected the report (HTTP \(status)).")
        case .transient:
            guard started == generation else { return .signedOut }
            return await enqueue(report)
        }
    }

    private static let signInMessage = "The server did not accept your sign-in. Sign in again and retry."

    /// Sends queued reports for the signed-in account if the server still allows them.
    func retryPending() async {
        loadPendingIfNeeded()
        guard !pending.isEmpty, !retrying else { return }
        retrying = true
        defer { retrying = false }
        let started = generation
        guard let session = await credentials(), started == generation else { return }
        let mine = pending.filter { $0.accountKey == session.accountKey }
        guard !mine.isEmpty else { return }
        let allowed: Bool
        do { allowed = try await readFlag(session) } catch { return }
        guard started == generation else { return }
        guard allowed else {
            // Not enabled for this account: whatever it queued is dropped, not sent.
            remove(Set(mine.map(\.id)))
            return
        }
        for report in mine {
            guard started == generation else { return }
            switch await post(report, session: session) {
            case .unauthorized: return
            case .sent, .rejected: remove([report.id])
            case .notEnabled:
                remove(Set(mine.map(\.id)))
                return
            case .transient: return
            }
        }
    }

    // MARK: - Building

    private func makeReport(
        note: String, context: ReportContext, perf: [ReaderPerformance.Sample], session: DiagnosticsUploadSession
    ) async -> Pending {
        let stamp = DiagnosticsUploader.timestamp(now())
        var header: [DiagnosticsUploader.Line] = [
            .init(ts: stamp, text: "report: v1 entry=\(context.entry)")
        ]
        let cleaned = DiagnosticsRedactor.redact(note)
        for chunk in Self.chunks(of: DiagnosticsUploader.truncated(cleaned, toBytes: Self.maxNoteBytes),
                                 bytes: Self.noteChunkBytes) {
            header.append(.init(ts: stamp, text: "note: \(chunk)"))
        }
        if context.bookID != nil || context.bookTitle != nil {
            let title = DiagnosticsRedactor.redact(context.bookTitle ?? "")
            header.append(.init(ts: stamp, text:
                "book: id=\(context.bookID ?? "") title=\(title) format=\(context.format ?? "")"))
        }
        if let locator = context.locator, !locator.isEmpty {
            header.append(.init(ts: stamp, text: "locator: \(DiagnosticsRedactor.redact(locator))"))
        }
        header.append(.init(ts: stamp, text: "build: \(appVersion) (\(build))"))
        header.append(.init(ts: stamp, text: "device: \(Self.deviceModel) \(ProcessInfo.processInfo.operatingSystemVersionString)"))

        var tail: [DiagnosticsUploader.Line] = []
        if let logSource,
           let entries = try? await logSource.recentEntries(since: nil, limit: Self.maxLogLines * 2) {
            let lines = entries.sorted { $0.date < $1.date }.compactMap { entry in
                DiagnosticsUploadFilter.text(for: entry).map {
                    DiagnosticsUploader.Line(ts: DiagnosticsUploader.timestamp(entry.date), text: "log: \($0)")
                }
            }
            tail += lines.suffix(Self.maxLogLines)
        }
        tail += perf.suffix(Self.maxPerfLines).compactMap { sample in
            ReaderPerformance.encode(sample).map { DiagnosticsUploader.Line(ts: stamp, text: "perf: \($0)") }
        }

        header = header.map { line in
            line.text.utf8.count > DiagnosticsUploader.maxLineBytes
                ? DiagnosticsUploader.Line(ts: line.ts,
                    text: DiagnosticsUploader.truncated(line.text, toBytes: DiagnosticsUploader.maxLineBytes))
                : line
        }
        var budget = Self.maxBatchBytes - header.reduce(0) { $0 + $1.bytes }
        var kept: [DiagnosticsUploader.Line] = []
        for line in tail.reversed() {    // newest first: the oldest lines are what is cut
            let line = line.text.utf8.count > DiagnosticsUploader.maxLineBytes
                ? DiagnosticsUploader.Line(ts: line.ts,
                    text: DiagnosticsUploader.truncated(line.text, toBytes: DiagnosticsUploader.maxLineBytes))
                : line
            guard line.bytes <= budget else { break }
            budget -= line.bytes
            kept.append(line)
        }
        let lines = (header + kept.reversed()).map { WireLine(ts: $0.ts, text: $0.text) }
        let seq = defaults.integer(forKey: Self.seqKey) + 1
        defaults.set(seq, forKey: Self.seqKey)
        return Pending(id: UUID(), accountKey: session.accountKey, seq: seq, lines: lines)
    }

    /// `text` in pieces of at most `bytes` UTF-8 bytes (scalar boundaries); newlines stay inside a piece.
    static func chunks(of text: String, bytes: Int) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        var used = 0
        for scalar in text.unicodeScalars {
            let width = UTF8.width(scalar)
            if used + width > bytes {
                out.append(String(current))
                current = String.UnicodeScalarView()
                used = 0
            }
            current.append(scalar)
            used += width
        }
        if !current.isEmpty || out.isEmpty { out.append(String(current)) }
        return out
    }

    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
    }

    // MARK: - Network

    private enum PostResult { case sent, notEnabled, unauthorized, rejected(Int), transient }

    private func post(_ report: Pending, session: DiagnosticsUploadSession) async -> PostResult {
        struct Body: Encodable {
            let deviceId: String
            let appVersion: String
            let build: String
            let kind = "report"
            let batchSeq: Int
            let lines: [WireLine]
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let body = try? encoder.encode(Body(
            deviceId: DiagnosticsUploader.stableDeviceID(defaults: defaults), appVersion: appVersion,
            build: build, batchSeq: report.seq, lines: report.lines)) else { return .rejected(0) }
        do {
            let response = try await transport.send(Self.request("POST", session, "/v1/diagnostics", body: body))
            switch response.statusCode {
            case 200..<300: return .sent
            case 401: return .unauthorized
            case 403: return .notEnabled
            case 400, 413, 422: return .rejected(response.statusCode)
            default: return .transient
            }
        } catch {
            return .transient
        }
    }

    private func readFlag(_ session: DiagnosticsUploadSession) async throws -> Bool {
        let response = try await transport.send(Self.request("GET", session, "/v1/me"))
        // 403: this credential may not use diagnostics at all, the same as the flag being off.
        if response.statusCode == 403 { return false }
        guard (200..<300).contains(response.statusCode) else { throw response.failure(message: "me", now: now()) }
        struct Flag: Decodable { let diagnosticsUpload: Bool? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return (try? decoder.decode(Flag.self, from: response.body))?.diagnosticsUpload ?? false
    }

    private static func isAuthRejection(_ error: ShpindexSyncError) -> Bool {
        if case .unauthorized = error { return true }
        if case .httpError(let status, _) = error { return status == 401 }
        return false
    }

    private static func request(_ method: String, _ session: DiagnosticsUploadSession, _ path: String,
                                body: Data? = nil) -> ShpindexHTTPRequest {
        var headers = ["Accept": "application/json", "Authorization": "Bearer \(session.token)"]
        if body != nil { headers["Content-Type"] = "application/json" }
        return .init(method: method, url: session.server.appending(path: path), headers: headers, body: body)
    }

    // MARK: - Queue file

    private func enqueue(_ report: Pending) async -> ReportOutcome {
        loadPendingIfNeeded()
        pending.append(report)
        if pending.count > Self.maxPending { pending.removeFirst(pending.count - Self.maxPending) }
        guard persist() else {
            pending.removeAll { $0.id == report.id }
            return .failed("Couldn't reach the server, and couldn't save the report to send later.")
        }
        return .queued
    }

    private func remove(_ ids: Set<UUID>) {
        pending.removeAll { ids.contains($0.id) }
        persist()
    }

    private func loadPendingIfNeeded() {
        guard !pendingLoaded else { return }
        pendingLoaded = true
        guard let data = try? Data(contentsOf: storeURL),
              let items = try? JSONDecoder().decode([Pending].self, from: data) else { return }
        pending = Array(items.suffix(Self.maxPending))
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(pending).write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }
}
