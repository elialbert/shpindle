// Purpose: Task 0254 — a small rolling on-disk copy of the app's log lines, so the lines
// before a hang or force-kill can be uploaded by the next launch.
//
// Layout: one `run-<ms>-<pid>.tail` (append-only, one line per entry:
// `<id>\t<epoch>\t<L|D>\t<text>`) and `.json` (pid, account, clean exit, opt-out, the ids
// uploaded and the batches posted but not answered) per process. `L` lines came from a `Logger` (the live upload may have sent them already);
// `D` lines were written straight here (the hang watchdog) and are only sent from the file.
//
// Key decisions:
// - Everything runs on one private utility queue: callers (main included) only enqueue, and
//   the watchdog can write while the main thread is blocked. No fsync: a written page
//   survives the process being killed.
// - What was uploaded is tracked by line id, never by time: an account boundary marks every
//   line written so far as gone, whatever the clock says, and a line is retired only when a
//   batch that carried it is accepted.
// - A batch's `batch_seq` and line ids are on disk before it is posted, so the next launch
//   resends an unanswered one under the same number and the server can drop the duplicate.
// - Lines are filtered and redacted (`DiagnosticsUploadFilter`) before they touch disk.
// - Bounded by line count and bytes; the file is rewritten only when it overshoots by a quarter.
//
// @coordinates-with: TailLogger.swift, DiagnosticsUploader.swift, MainThreadWatchdog.swift

import Foundation
import os
import UIKit

final class DiagnosticsTail: Sendable {
    struct Line: Sendable, Equatable {
        /// Unique within its run; lines are never renumbered.
        let id: Int
        let date: Date
        let direct: Bool
        let text: String
    }

    /// An earlier process's tail that still has lines to send.
    struct PreviousRun: Sendable, Equatable {
        let id: String
        let pid: Int32
        let account: String?
        let cleanExit: Bool
        /// The newest line written, sent or not.
        let lastDate: Date
        let unsent: [Line]
        /// Batches that were posted without an answer; their lines are also in `unsent`.
        let reserved: [Reservation]
    }

    /// The lines a posted batch carried.
    struct Reservation: Codable, Sendable, Equatable {
        let seq: Int
        let ids: IndexSet
    }

    /// One line of a batch about to be posted: by id when it came from the file, else (a line
    /// read back from the OS log) by its text and time.
    struct Claim: Sendable {
        let id: Int?
        let date: Date
        let text: String
    }

    private struct Meta: Codable {
        var pid: Int32
        var account: String?
        var cleanExit = false
        /// The server said no uploads while this run was writing: its file is never sent.
        var optedOut = false
        var sent = IndexSet()
        var reserved: [Reservation] = []
    }

    private struct State {
        var handle: FileHandle?
        var meta: Meta
        var nextID = 0
        var lines = 0
        var bytes = 0
    }

    static let maxLines = 2000
    static let maxBytes = 384 * 1024
    static let keptPreviousRuns = 3

    static let shared = DiagnosticsTail(
        directory: URL.applicationSupportDirectory.appending(path: "DiagnosticsTail", directoryHint: .isDirectory))

    let runID: String
    private let directory: URL
    private let maxLines: Int
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "com.elialbert.shpindle.diagnostics-tail", qos: .utility)
    /// Touched only on `queue`; the lock is what lets the class be `Sendable`.
    private let state: OSAllocatedUnfairLock<State>

    init(directory: URL, pid: Int32 = ProcessInfo.processInfo.processIdentifier, started: Date = Date(),
         maxLines: Int = DiagnosticsTail.maxLines, maxBytes: Int = DiagnosticsTail.maxBytes) {
        self.directory = directory
        self.maxLines = maxLines
        self.maxBytes = maxBytes
        let id = String(format: "run-%013lld-%d", Int64(started.timeIntervalSince1970 * 1000), pid)
        runID = id
        state = OSAllocatedUnfairLock(uncheckedState: State(meta: Meta(pid: pid)))
        queue.async { [self] in open() }
    }

    // MARK: - Writing

    func append(_ entry: DiagnosticsLogEntry) {
        queue.async { [self] in
            guard let text = DiagnosticsUploadFilter.text(for: entry) else { return }
            write(date: entry.date, direct: false, text: text)
        }
    }

    /// A line that goes to the file only (not the OS log).
    func appendDirect(_ text: String, at date: Date = Date()) {
        queue.async { [self] in write(date: date, direct: true, text: text) }
    }

    /// The account the lines from now on belong to.
    func setAccount(_ account: String?) {
        queue.async { [self] in updateMeta { $0.account = account } }
    }

    /// `wait`: the process is about to exit.
    func setCleanExit(_ clean: Bool, wait: Bool = false) {
        let work: @Sendable () -> Void = { [self] in updateMeta { $0.cleanExit = clean } }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    // MARK: - Reading and acknowledging

    /// Earlier runs, oldest first. Runs with nothing left to send are removed.
    func previousRuns() -> [PreviousRun] {
        queue.sync {
            previousRunIDs().compactMap { id in
                guard let run = load(id), !run.unsent.isEmpty else {
                    remove(id)
                    return nil
                }
                return run
            }
        }
    }

    /// Records, before it is posted, which lines of `run` batch `seq` carries. On disk when
    /// this returns.
    func reserve(run: String, seq: Int, claims: [Claim]) {
        queue.sync {
            guard var meta = run == runID ? state.withLockUnchecked({ $0.meta }) : readMeta(run) else { return }
            let ids = match(claims, run: run, meta: meta)
            guard !ids.isEmpty else { return }
            meta.reserved.append(.init(seq: seq, ids: ids))
            store(meta, run)
        }
    }

    /// The server accepted batch `seq`: its lines of `run` are done.
    func acknowledge(run: String, seq: Int) {
        queue.async { [self] in
            guard var meta = run == runID ? state.withLockUnchecked({ $0.meta }) : readMeta(run) else { return }
            for batch in meta.reserved where batch.seq == seq { meta.sent.formUnion(batch.ids) }
            meta.reserved.removeAll { $0.seq == seq }
            store(meta, run)
            if run != runID, load(run)?.unsent.isEmpty ?? true { remove(run) }
        }
    }

    /// An earlier run that is not to be sent (another account's).
    func discard(run: String) {
        queue.async { [self] in remove(run) }
    }

    /// Upload is off for this account: earlier runs go, and this one is never sent.
    func optOut() {
        queue.async { [self] in
            previousRunIDs().forEach(remove)
            updateMeta { $0.optedOut = true }
        }
    }

    /// An account boundary: nothing written before this call is ever sent. By position in
    /// the file, so a changed clock cannot move lines across it.
    func discardAll() {
        queue.async { [self] in
            previousRunIDs().forEach(remove)
            let written = state.withLockUnchecked { $0.nextID }
            updateMeta {
                $0.sent = IndexSet(integersIn: 0..<written)
                $0.reserved = []
                $0.optedOut = false
            }
        }
    }

    /// Returns once everything enqueued so far is on disk (tests).
    func waitUntilWritten() { queue.sync {} }

    // MARK: - Queue-confined

    private func url(_ run: String, _ ext: String) -> URL { directory.appending(path: "\(run).\(ext)") }

    private func open() {
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)

        previousRunIDs().dropLast(Self.keptPreviousRuns).forEach(remove)
        files.createFile(atPath: url(runID, "tail").path, contents: nil)
        let handle = try? FileHandle(forWritingTo: url(runID, "tail"))
        state.withLockUnchecked { $0.handle = handle }
        updateMeta { _ in }
    }

    private func previousRunIDs() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("run-") }.map { String($0.prefix { $0 != "." }) })
            .subtracting([runID])
            .sorted()    // the zero-padded start time sorts first
    }

    private func remove(_ run: String) {
        try? FileManager.default.removeItem(at: url(run, "tail"))
        try? FileManager.default.removeItem(at: url(run, "json"))
    }

    private func readMeta(_ run: String) -> Meta? {
        (try? Data(contentsOf: url(run, "json"))).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
    }

    private func writeMeta(_ meta: Meta, _ run: String) {
        guard let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: url(run, "json"), options: .atomic)
    }

    private func store(_ meta: Meta, _ run: String) {
        if run == runID { updateMeta { $0 = meta } } else { writeMeta(meta, run) }
    }

    private func match(_ claims: [Claim], run: String, meta: Meta) -> IndexSet {
        guard let data = try? Data(contentsOf: url(run, "tail")) else { return [] }
        var taken = meta.sent
        for batch in meta.reserved { taken.formUnion(batch.ids) }
        var ids = IndexSet()
        var byText: [String: [Line]] = [:]
        if claims.contains(where: { $0.id == nil }) {
            for line in Self.decode(data) where !line.direct && !taken.contains(line.id) {
                byText[line.text, default: []].append(line)
            }
        }
        for claim in claims {
            if let id = claim.id {
                ids.insert(id)
                continue
            }
            let text = Self.stored(claim.text)
            // The tail stamps a line just before the OS log does, so ours is the latest one not
            // after the claim. A later one is a different line, even with the same text.
            guard let candidates = byText[text],
                  let best = candidates.indices
                      .filter({ (-0.001...1).contains(claim.date.timeIntervalSince(candidates[$0].date)) })
                      .max(by: { candidates[$0].date < candidates[$1].date }) else { continue }
            ids.insert(candidates[best].id)
            byText[text]?.remove(at: best)
        }
        return ids
    }

    private func updateMeta(_ change: (inout Meta) -> Void) {
        let meta = state.withLockUnchecked { state in
            change(&state.meta)
            return state.meta
        }
        writeMeta(meta, runID)
    }

    /// A line's text as the file holds it.
    private static func stored(_ text: String) -> String {
        DiagnosticsUploader.truncated(text, toBytes: DiagnosticsUploader.maxLineBytes)
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func encode(_ line: Line) -> Data {
        Data("\(line.id)\t\(line.date.timeIntervalSince1970)\t\(line.direct ? "D" : "L")\t\(stored(line.text))\n".utf8)
    }

    private static func decode(_ data: Data) -> [Line] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { row in
            let parts = row.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            // A line cut off by the kill has fewer parts.
            guard parts.count == 4, let id = Int(parts[0]), let time = Double(parts[1]) else { return nil }
            return Line(id: id, date: Date(timeIntervalSince1970: time), direct: parts[2] == "D", text: String(parts[3]))
        }
    }

    private func load(_ run: String) -> PreviousRun? {
        guard let meta = readMeta(run), !meta.optedOut,
              let data = try? Data(contentsOf: url(run, "tail")) else { return nil }
        let lines = Self.decode(data)
        guard let last = lines.map(\.date).max() else { return nil }
        return PreviousRun(id: run, pid: meta.pid, account: meta.account, cleanExit: meta.cleanExit,
                           lastDate: last, unsent: lines.filter { !meta.sent.contains($0.id) },
                           reserved: meta.reserved)
    }

    private func write(date: Date, direct: Bool, text: String) {
        let overshoot = state.withLockUnchecked { state in
            let data = Self.encode(.init(id: state.nextID, date: date, direct: direct, text: text))
            do { try state.handle?.write(contentsOf: data) } catch { return false }
            state.nextID += 1
            state.lines += 1
            state.bytes += data.count
            return state.lines > maxLines + maxLines / 4 || state.bytes > maxBytes
        }
        if overshoot { trim() }
    }

    /// Keeps the newest lines: at most `maxLines`, and three quarters of `maxBytes`.
    private func trim() {
        let file = url(runID, "tail")
        guard let data = try? Data(contentsOf: file) else { return }
        var kept: [Data.SubSequence] = []
        var bytes = 0
        for row in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard kept.count < maxLines, bytes + row.count + 1 <= maxBytes * 3 / 4 else { break }
            bytes += row.count + 1
            kept.append(row)
        }
        var out = Data(capacity: bytes)
        for row in kept.reversed() {
            out.append(contentsOf: row)
            out.append(UInt8(ascii: "\n"))
        }
        guard (try? out.write(to: file, options: .atomic)) != nil,
              let handle = try? FileHandle(forWritingTo: file) else { return }
        _ = try? handle.seekToEnd()
        state.withLockUnchecked {
            try? $0.handle?.close()
            $0.handle = handle
            $0.lines = kept.count
            $0.bytes = out.count
        }
    }

    // MARK: - App lifecycle

    /// Records whether the app left cleanly (background or terminate) and watches the main
    /// thread while it is in the foreground.
    func monitorApp(watchdog: MainThreadWatchdog, center: NotificationCenter = .default) {
        // These are posted on the main thread; `queue: nil` runs the block right there.
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [self] _ in
            watchdog.stop()
            setCleanExit(true)
        }
        _ = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [self] _ in
            setCleanExit(false)
            watchdog.start()
        }
        _ = center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { [self] _ in
            setCleanExit(true, wait: true)
        }
        watchdog.start()
    }
}
