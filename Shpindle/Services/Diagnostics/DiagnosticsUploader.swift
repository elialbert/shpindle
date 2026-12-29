// Purpose: Task 0188 — uploads the app's performance samples and log lines to Shpindex
// (`POST /v1/diagnostics`, spec §25) when the server allows it for this account.
//
// Key decisions:
// - Upload nothing unless `GET /v1/me` says `diagnostics_upload: true` (re-read at most
//   hourly, on account change and after a 403). No account: nothing is collected or sent.
// - An actor, so JSON, OSLog reads and the network all run off the main thread, over
//   the sync coordinator's own transport (its URLSession).
// - Each kind has a pending list (capped at ~2 MB, oldest dropped) and at most one
//   in-flight batch. A batch keeps its `batch_seq` and lines until the server answers
//   200, so a retry after a lost response is a harmless duplicate (§25 keys on
//   (user, device_id, kind, batch_seq)). `batch_seq` and `device_id` persist in defaults.
// - Failures back off (doubling from 60 s, capped at 1 h; a server Retry-After is honoured
//   in full, however long; 15 min on 403). A 4xx that a retry cannot fix (400/413/422)
//   drops the batch so it cannot wedge the queue.
// - `accountChanged()` runs the moment the account changes, ahead of any queued flush: it
//   bumps `generation` (a flush already awaiting the network then writes nothing back and
//   sends nothing more), cancels running flushes, and sets the boundary — pending lines and
//   undrained perf records are dropped and a marker is written into the log; only lines after
//   it are ever read — so a new account gets nothing from before its sign-in.
// - The place reached in the log is a position (that marker, then the last entries read),
//   never a wall-clock time: the phone's clock can be changed between accounts.
// - Flushes chain: each waits for the one before it. Every flush removes itself from the
//   live set when it ends; nothing depends on another suspended caller.
// - Batches are bounded by their JSON-ESCAPED size (a line of quotes doubles), and a line is
//   cut to 4096 UTF-8 bytes, the server's limit.
// - Nothing here touches UserDefaults until the first flush (off main).
// - Log lines pass `DiagnosticsUploadFilter` first: no book text leaves the device.
//
// @coordinates-with: PerformanceUploadBuffer.swift, DiagnosticsUploadController.swift,
//   DiagnosticsLogStore.swift, ShpindexSyncCoordinator+Diagnostics.swift

import Foundation
import os
import OSLog

struct DiagnosticsUploadSession: Sendable, Equatable {
    let server: URL
    let token: String
    /// Identifies the account: pending lines never cross accounts.
    let accountKey: String
}

struct DiagnosticsUploadStatus: Sendable, Equatable {
    var host: String?
    var lastSent: Date?
}

actor DiagnosticsUploader {
    enum Kind: String, Sendable, CaseIterable { case perf, log, crash, metrics }
    enum Reason: String, Sendable { case foreground, background, periodic, accountChanged }

    struct Line: Sendable, Equatable {
        let ts: String
        let text: String
        /// Upper bound of this line's size in the encoded JSON body.
        let bytes: Int
        /// Task 0254: the tail line to acknowledge once this one is sent.
        let mark: TailMark?

        init(ts: String, text: String, mark: TailMark? = nil) {
            self.mark = mark
            self.ts = ts
            self.text = text
            // `{"ts":"…","text":"…"},` is 22 bytes of structure.
            bytes = Self.escapedBytes(ts) + Self.escapedBytes(text) + 24
        }

        /// Bytes of a JSON string's contents: `"`, `\` and `/` take two, control characters
        /// at most six (counted generously), everything else its UTF-8 length.
        static func escapedBytes(_ string: String) -> Int {
            var n = 0
            for b in string.utf8 {
                switch b {
                case 0x22, 0x5C, 0x2F: n += 2
                case 0x00..<0x20, 0x7F: n += 6
                default: n += 1
                }
            }
            return n
        }
    }

    struct TailMark: Sendable, Equatable {
        let run: String
        /// The tail line's id; nil for a line read from the OS log, matched by text and time.
        var id: Int?
        /// nil: a line with no copy in the tail (the previous-run header).
        var date: Date?
    }

    struct Batch: Sendable, Equatable {
        let seq: Int
        let lines: [Line]
    }

    static let maxPendingBytes = 2 * 1024 * 1024
    static let maxBatchBytes = 900 * 1024
    static let maxBatchLines = 5000
    static let maxLineBytes = 4096
    static let flagRecheck: TimeInterval = 3600
    static let logFetchLimit = 5000

    private struct KindState {
        var pending: [Line] = []
        var pendingBytes = 0
        /// Batches an earlier process posted without an answer, to resend under their numbers.
        var replay: [Batch] = []
        var inflight: Batch?
    }

    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "DiagnosticsUpload")
    static let deviceIDKey = "diagnostics.deviceID"
    static let lastSentKey = "diagnostics.lastSent"
    static func seqKey(_ kind: Kind) -> String { "diagnostics.seq.\(kind.rawValue)" }

    private let credentials: @Sendable () async -> DiagnosticsUploadSession?
    private let transport: any ShpindexHTTPTransport
    private let defaults: UserDefaults
    private let perf: PerformanceUploadBuffer
    private let logSource: DiagnosticsLogSource?
    private let tail: DiagnosticsTail?
    /// Earlier runs already queued (cleared with the pending lines).
    private var queuedRuns: Set<String> = []
    private let now: @Sendable () -> Date
    private let appVersion: String
    private let build: String
    private let onStatus: @Sendable (DiagnosticsUploadStatus) async -> Void

    private var states: [Kind: KindState] = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, KindState()) })
    private var account: String?
    /// A server Retry-After is honoured up to a day.
    static let maxRetryAfterSeconds: Int64 = 86_400
    private var generation = 0
    /// Bumped whenever pending lines are discarded for a boundary (account change, sign-out).
    /// Submitters read it when they capture data; a late submission with an older epoch is dropped.
    private nonisolated let epochLock = OSAllocatedUnfairLock(initialState: 0)
    nonisolated var epoch: Int { epochLock.withLock { $0 } }
    /// The first account binding since launch has happened; only that one keeps early submissions.
    private var initialBindingDone = false
    private var enabled = false
    private var flagCheckedAt: Date?
    private var nextAttempt: Date = .distantPast
    private var failures = 0
    /// Flushes that have not ended, by token; each chains behind the one before it.
    private var flushTasks: [Int: Task<Void, Never>] = [:]
    private var flushTail: Task<Void, Never>?
    private var flushToken = 0
    private var lastSent: Date?
    private var lastSentLoaded = false
    /// How far into the log has been queued. In memory: the OS log read back is this process only.
    private var logCursor = LogCursor.start

    private enum LogCursor {
        case start
        /// Nothing before the marker with this token may be read.
        case boundary(String)
        /// The last entries queued, oldest first (more than one, as the store can evict).
        case seen([DiagnosticsLogEntry])
    }
    private static let seenLimit = 32

    init(
        credentials: @escaping @Sendable () async -> DiagnosticsUploadSession?,
        transport: any ShpindexHTTPTransport,
        defaults: UserDefaults = .standard,
        perf: PerformanceUploadBuffer,
        logSource: DiagnosticsLogSource? = OSLogDiagnosticsSource(),
        tail: DiagnosticsTail? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        onStatus: @escaping @Sendable (DiagnosticsUploadStatus) async -> Void = { _ in }
    ) {
        self.credentials = credentials
        self.transport = transport
        self.defaults = defaults
        self.perf = perf
        self.logSource = logSource
        self.tail = tail
        self.now = now
        self.appVersion = appVersion
        self.build = build
        self.onStatus = onStatus
    }

    private func loadPersistedIfNeeded() {
        guard !lastSentLoaded else { return }
        lastSentLoaded = true
        let saved = defaults.double(forKey: Self.lastSentKey)
        lastSent = saved > 0 ? Date(timeIntervalSince1970: saved) : nil
    }

    /// Stable per install (a reinstall gets a new id, so its batch numbers cannot
    /// collide with the old ones' receipts).
    var deviceID: String { Self.stableDeviceID(defaults: defaults) }

    private static let deviceIDLock = NSLock()

    /// Shared with the report sender (task 0190); the lock keeps two first uses on one id.
    static func stableDeviceID(defaults: UserDefaults) -> String {
        deviceIDLock.lock()
        defer { deviceIDLock.unlock() }
        if let id = defaults.string(forKey: deviceIDKey), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: deviceIDKey)
        return id
    }

    func pendingCount(_ kind: Kind) -> Int { states[kind]?.pending.count ?? 0 }
    func inflight(_ kind: Kind) -> Batch? { states[kind]?.inflight }
    func isEnabled() -> Bool { enabled }

    // MARK: - Flush

    /// Collects new lines and sends what the server will take. Calls queue behind one
    /// another, so a background flush never returns while an earlier one is still running.
    func flush(_ reason: Reason) async {
        let previous = flushTail
        flushToken += 1
        let token = flushToken
        let task = Task(priority: .utility) {
            await previous?.value
            await self.runFlush(reason)
            self.flushEnded(token)
        }
        flushTail = task
        flushTasks[token] = task
        await task.value
    }

    private func flushEnded(_ token: Int) {
        flushTasks[token] = nil
        if flushToken == token { flushTail = nil }
    }

    /// The account changed (sign-in, sign-out, token rejected). Runs ahead of any awaiting
    /// work: whatever flush is in flight stops sending, and nothing from before now reaches
    /// the next account.
    func accountChanged() async {
        flushTasks.values.forEach { $0.cancel() }
        resetState(account: nil, boundary: true, stopCapture: false)   // the flush that follows decides
        await onStatus(.init(host: nil, lastSent: nil))
    }

    private func runFlush(_ reason: Reason) async {
        guard !Task.isCancelled else { return }
        loadPersistedIfNeeded()
        guard let session = await credentials() else {
            await reset(account: nil)
            return
        }
        if session.accountKey != account { await reset(account: session.accountKey, keepPending: !initialBindingDone) }
        let started = generation
        guard !Task.isCancelled else { return }
        let host = session.server.host() ?? session.server.absoluteString

        if now() < nextAttempt { return }
        let stale = flagCheckedAt.map { now().timeIntervalSince($0) >= Self.flagRecheck } ?? true
        // An earlier run's lines are never posted on a cached answer: it may have been revoked.
        if stale || tail?.previousRuns().isEmpty == false {
            // Samples taken before the flag is known are kept, bounded, until it says no.
            perf.setCapturing(true)
            do {
                let allowed = try await readFlag(session)
                guard generation == started else { return }
                flagCheckedAt = now()
                enabled = allowed
                if !allowed {
                    clearPending()
                    tail?.optOut()
                    perf.setCapturing(false)
                    await publish(host: nil)
                    return
                }
                // A forced re-read says nothing about posting: keep the backoff growing.
                if stale { succeeded() }
            } catch {
                guard generation == started else { return }
                failed(error)
                return
            }
        }
        guard enabled else { return }
        await publish(host: host)
        guard generation == started else { return }

        collectPreviousRuns(account: session.accountKey)
        collectPerf()
        await collectLogs()
        guard generation == started else { return }

        for kind in Kind.allCases {
            while generation == started, !Task.isCancelled, let batch = nextBatch(kind) {
                do {
                    try await send(batch, kind: kind, session: session, sessionGeneration: started)
                    guard generation == started else { return }
                    states[kind]?.inflight = nil
                    acknowledge(batch)
                    sentOK(at: now())
                    await publish(host: host)
                } catch {
                    guard generation == started else { return }
                    if Self.isPermanentRejection(error) {
                        // Not acknowledged: its tail lines stay for the next launch to offer again.
                        Self.logger.error("Diagnostics batch \(batch.seq, privacy: .public) rejected, \(batch.lines.count, privacy: .public) lines dropped from this run's queue: \(error.shpindexLogSummary, privacy: .public)")
                        states[kind]?.inflight = nil
                        continue
                    }
                    failed(error)
                    return
                }
            }
        }
    }

    // MARK: - Collection

    /// Task 0254: what an earlier process logged and never sent, with its original times,
    /// behind one line that says whose it is. Only for the account those lines were written under.
    private func collectPreviousRuns(account: String) {
        guard let tail else { return }
        for run in tail.previousRuns() where !queuedRuns.contains(run.id) {
            guard run.account == account else {
                tail.discard(run: run.id)
                continue
            }
            queuedRuns.insert(run.id)
            guard let first = run.unsent.first else { continue }
            let header = Line(ts: Self.timestamp(first.date),
                              text: "previous-run tail pid=\(run.pid) lastTs=\(Self.timestamp(run.lastDate)) cleanExit=\(run.cleanExit)",
                              mark: .init(run: run.id))
            func wire(_ line: DiagnosticsTail.Line) -> Line {
                // The file's escaped newlines can push a line back over the server's limit.
                Line(ts: Self.timestamp(line.date), text: Self.truncated(line.text, toBytes: Self.maxLineBytes),
                     mark: .init(run: run.id, id: line.id, date: line.date))
            }
            var reserved = IndexSet()
            for batch in run.reserved {
                reserved.formUnion(batch.ids)
                let lines = run.unsent.filter { batch.ids.contains($0.id) }.map(wire)
                guard !lines.isEmpty else { continue }
                states[.log]?.replay.append(
                    Batch(seq: batch.seq, lines: (lines.count < Self.maxBatchLines ? [header] : []) + lines))
            }
            let rest = run.unsent.filter { !reserved.contains($0.id) }
            if !rest.isEmpty { enqueue([header] + rest.map(wire), kind: .log) }
        }
    }

    private func acknowledge(_ batch: Batch) {
        for run in Set(batch.lines.compactMap { $0.mark?.run }) { tail?.acknowledge(run: run, seq: batch.seq) }
    }

    private func collectPerf() {
        let records = perf.drain()
        guard !records.isEmpty else { return }
        let lines = records.compactMap { record -> Line? in
            guard let text = ReaderPerformance.encode(record.sample) else { return nil }
            return Line(ts: Self.timestamp(record.date), text: text)
        }
        enqueue(lines, kind: .perf)
    }

    /// The entries after the cursor, in the log's own order, or nil when the cursor's place
    /// is not in `entries` and older lines might be.
    private func unread(_ entries: [DiagnosticsLogEntry]) -> ArraySlice<DiagnosticsLogEntry>? {
        let reached: Int?
        switch logCursor {
        case .start:
            return entries[...]
        case .boundary(let token):
            reached = entries.lastIndex {
                $0.category == OSLogDiagnosticsSource.boundaryCategory && $0.message == token
            }
        case .seen(let seen):
            reached = entries.lastIndex { seen.contains($0) }
        }
        if let reached { return entries[(reached + 1)...] }
        // A full fetch that no longer holds it: newer lines pushed it out, so all are newer.
        return entries.count >= Self.logFetchLimit ? entries[...] : nil
    }

    private func markLogBoundary() {
        let token = UUID().uuidString
        logSource?.markBoundary(token)
        logCursor = .boundary(token)
    }

    private func collectLogs() async {
        guard let logSource else { return }
        let started = generation
        guard let entries = try? await logSource.recentEntries(since: nil, limit: Self.logFetchLimit),
              generation == started else { return }
        guard let fresh = unread(entries) else {
            // The place reached is gone and we cannot tell old from new: start over from here.
            markLogBoundary()
            return
        }
        guard !fresh.isEmpty else { return }
        var seen: [DiagnosticsLogEntry] = []
        if case .seen(let earlier) = logCursor { seen = earlier }
        logCursor = .seen((seen + fresh).suffix(Self.seenLimit))
        enqueue(fresh.filter { $0.category != OSLogDiagnosticsSource.boundaryCategory }.compactMap { entry in
            DiagnosticsUploadFilter.text(for: entry).map {
                Line(ts: Self.timestamp(entry.date), text: $0,
                     mark: tail.map { .init(run: $0.runID, date: entry.date) })
            }
        }, kind: .log)
    }

    /// Whether a submission captured at `epoch` would be kept now. Callers check this before they
    /// build any strings: it is false once the account moved on, while the server flag is known to be
    /// off, or while the kind's pending queue is already past half the cap (backpressure).
    func accepts(kind: Kind, epoch submitted: Int) -> Bool {
        guard submitted == epoch else { return false }
        if flagCheckedAt != nil, !enabled { return false }
        return (states[kind]?.pendingBytes ?? 0) < Self.maxPendingBytes / 2
    }

    /// Queues device-level lines (a MetricKit report, the launch heartbeat) for `kind`. They wait
    /// for the next flush, which sends them only if the server flag allows it. Dropped when the
    /// account changed since `epoch` was read, or while the flag is known to be off.
    func submit(_ texts: [String], kind: Kind, at date: Date, epoch submitted: Int) {
        guard submitted == epoch, !(flagCheckedAt != nil && !enabled) else { return }
        let ts = Self.timestamp(date)
        enqueue(texts.map { Line(ts: ts, text: $0) }, kind: kind)
    }

    /// Appends, then drops the oldest pending lines past the byte cap.
    func enqueue(_ lines: [Line], kind: Kind) {
        var state = states[kind] ?? KindState()
        for line in lines {
            let trimmed = line.text.utf8.count > Self.maxLineBytes
                ? Line(ts: line.ts, text: Self.truncated(line.text, toBytes: Self.maxLineBytes), mark: line.mark) : line
            state.pending.append(trimmed)
            state.pendingBytes += trimmed.bytes
        }
        var drop = 0
        while state.pendingBytes > Self.maxPendingBytes, drop < state.pending.count {
            state.pendingBytes -= state.pending[drop].bytes
            drop += 1
        }
        if drop > 0 { state.pending.removeFirst(drop) }
        states[kind] = state
    }

    /// `text` cut to at most `limit` UTF-8 bytes, on a character (scalar) boundary.
    static func truncated(_ text: String, toBytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var out = String.UnicodeScalarView()
        var used = 0
        for scalar in text.unicodeScalars {
            let width = UTF8.width(scalar)
            if used + width > limit { break }
            used += width
            out.append(scalar)
        }
        return String(out)
    }

    /// The batch to send next: the one still awaiting an answer, else a new one.
    private func nextBatch(_ kind: Kind) -> Batch? {
        guard var state = states[kind] else { return nil }
        if let inflight = state.inflight { return inflight }
        if !state.replay.isEmpty {
            let batch = state.replay.removeFirst()
            state.inflight = batch
            states[kind] = state
            return batch
        }
        guard !state.pending.isEmpty else { return nil }
        // One earlier run per batch: its number is recorded with that run alone.
        let earlier = { (line: Line) -> String? in line.mark.flatMap { $0.run == self.tail?.runID ? nil : $0.run } }
        let source = earlier(state.pending[0])
        var taken = 0
        var bytes = 0
        for line in state.pending {
            if earlier(line) != source { break }
            if taken >= Self.maxBatchLines || (taken > 0 && bytes + line.bytes > Self.maxBatchBytes) { break }
            bytes += line.bytes
            taken += 1
        }
        let lines = Array(state.pending.prefix(taken))
        state.pending.removeFirst(taken)
        state.pendingBytes -= bytes
        let seq = defaults.integer(forKey: Self.seqKey(kind)) + 1
        defaults.set(seq, forKey: Self.seqKey(kind))
        let batch = Batch(seq: seq, lines: lines)
        state.inflight = batch
        states[kind] = state
        reserve(batch)
        return batch
    }

    /// Before the POST: a process killed after the server took the batch must resend it
    /// under the same number.
    private func reserve(_ batch: Batch) {
        guard let tail else { return }
        var claims: [String: [DiagnosticsTail.Claim]] = [:]
        for line in batch.lines {
            guard let mark = line.mark, let date = mark.date else { continue }
            claims[mark.run, default: []].append(.init(id: mark.id, date: date, text: line.text))
        }
        for (run, lines) in claims { tail.reserve(run: run, seq: batch.seq, claims: lines) }
    }

    // MARK: - Network

    private struct MeFlag: Decodable { let diagnosticsUpload: Bool? }

    private func readFlag(_ session: DiagnosticsUploadSession) async throws -> Bool {
        let response = try await transport.send(Self.request("GET", session, "/v1/me"))
        guard (200..<300).contains(response.statusCode) else { throw response.failure(message: "me", now: now()) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return (try? decoder.decode(MeFlag.self, from: response.body))?.diagnosticsUpload ?? false
    }

    private struct Payload: Encodable {
        struct WireLine: Encodable { let ts: String; let text: String }
        let deviceId: String
        let appVersion: String
        let build: String
        let kind: String
        let batchSeq: Int
        let lines: [WireLine]
    }

    private func send(_ batch: Batch, kind: Kind, session: DiagnosticsUploadSession, sessionGeneration: Int) async throws {
        let payload = Payload(
            deviceId: deviceID, appVersion: appVersion, build: build, kind: kind.rawValue,
            batchSeq: batch.seq, lines: batch.lines.map { .init(ts: $0.ts, text: $0.text) })
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(payload)
        try Task.checkCancellation()    // the session fence: nothing posts once invalidated
        guard generation == sessionGeneration else { throw CancellationError() }
        let response = try await transport.send(Self.request("POST", session, "/v1/diagnostics", body: body))
        guard (200..<300).contains(response.statusCode) else { throw response.failure(message: "diagnostics", now: now()) }
    }

    private static func request(_ method: String, _ session: DiagnosticsUploadSession, _ path: String,
                                body: Data? = nil) -> ShpindexHTTPRequest {
        var headers = ["Accept": "application/json", "Authorization": "Bearer \(session.token)"]
        if body != nil { headers["Content-Type"] = "application/json" }
        return .init(method: method, url: session.server.appending(path: path), headers: headers, body: body)
    }

    // MARK: - State

    private func sentOK(at date: Date) {
        lastSent = date
        defaults.set(date.timeIntervalSince1970, forKey: Self.lastSentKey)
        succeeded()
    }

    private func succeeded() {
        failures = 0
        nextAttempt = .distantPast
    }

    private func failed(_ error: Error) {
        failures += 1
        // Only the exponential backoff is capped; a server's Retry-After is kept whole.
        var delay = min(60 * pow(2, Double(min(failures, 20) - 1)), 3600)
        switch error as? ShpindexSyncError {
        case .retryAfter(_, let wait):
            let parts = wait.components
            // Clamp in Int64 first so no huge server value reaches a Double or Int conversion.
            let whole = min(max(parts.seconds, 0), Self.maxRetryAfterSeconds)
            let seconds = whole >= Self.maxRetryAfterSeconds
                ? Double(Self.maxRetryAfterSeconds) : Double(whole) + Double(parts.attoseconds) / 1e18
            delay = max(delay, seconds)
        case .httpError(403, _):
            delay = max(delay, 900)
            flagCheckedAt = nil    // the flag may have been revoked
        default: break
        }
        nextAttempt = now().addingTimeInterval(delay)
        Self.logger.notice("Diagnostics upload failed (\(error.shpindexLogSummary, privacy: .public)); next try in \(delay, format: .fixed(precision: 0), privacy: .public) s")
    }

    private static func isPermanentRejection(_ error: Error) -> Bool {
        guard case .httpError(let status, _) = error as? ShpindexSyncError else { return false }
        return [400, 413, 422].contains(status)
    }

    private func clearPending() {
        states = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, KindState()) })
        queuedRuns = []
    }

    /// The account the credentials now name (or none), seen at a flush.
    /// `keepPending`: the first account seen since launch keeps what MetricKit and the launch
    /// heartbeat queued before the first flush (they belong to this device, not an account).
    private func reset(account new: String?, keepPending: Bool = false) async {
        resetState(account: new, boundary: account != nil, stopCapture: new == nil, keepPending: keepPending)
        await onStatus(.init(host: nil, lastSent: lastSent))
    }

    /// Nothing carries over to a new account, and the flag is read again. With `boundary`
    /// the previous account's leftovers go too: undrained perf records, and every log line
    /// up to now (the log cursor).
    private func resetState(account new: String?, boundary: Bool, stopCapture: Bool, keepPending: Bool = false) {
        generation += 1
        initialBindingDone = true
        if !keepPending { epochLock.withLock { $0 += 1 } }
        if boundary {
            lastSentLoaded = true
            lastSent = nil
            defaults.removeObject(forKey: Self.lastSentKey)
            _ = perf.drain()
            markLogBoundary()
            tail?.discardAll()
        }
        if let new { tail?.setAccount(new) }
        account = new
        enabled = false
        flagCheckedAt = nil
        failures = 0
        nextAttempt = .distantPast
        if !keepPending { clearPending() }
        if stopCapture { perf.setCapturing(false) }
    }

    private func publish(host: String?) async {
        await onStatus(.init(host: host, lastSent: lastSent))
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// What may leave the device from the app log: no book text. Whole categories that carry
/// page text are dropped, and quoted text fields are blanked in every other category.
enum DiagnosticsUploadFilter {
    /// `reopen` (DEBUG only, task 0127) logs the visible page text and the anchor's context.
    /// Categories whose lines carry book text: `reopen` (text/was/anchor) and read-aloud
    /// (`tts`/`TTS`: quote=, reads=, first words=, start(page)=). Compared case-insensitively.
    static let excludedCategories: Set<String> = ["reopen", "tts"]
    static let textPlaceholder = "‹text›"

    private static let scrubs: [NSRegularExpression] = [
        // text="…" / was="…" / top="…" (PositionTrace's page words, also from.top and to.top);
        // quoted, may span lines, and the closing quote may have been cut off.
        #"\b(text|was|top)="[^"]*(?:"|\z)"#,
        // anchor=12/30 "…"
        #"(anchor=\d+/\d+ )"[^"]*""#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// The text of the line to upload for `entry`, or nil to leave it out.
    static func text(for entry: DiagnosticsLogEntry) -> String? {
        guard !excludedCategories.contains(entry.category.lowercased()) else { return nil }
        // Before redaction, which could otherwise eat a field's closing quote.
        var text = entry.message
        for (index, regex) in scrubs.enumerated() {
            let template = index == 0 ? "$1=\"\(textPlaceholder)\"" : "$1\"\(textPlaceholder)\""
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
        }
        return DiagnosticsLogStore.lineBody(.init(
            date: entry.date, level: entry.level, category: entry.category, message: text))
    }
}
