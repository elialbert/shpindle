// Purpose: Task 0254 — a small rolling on-disk copy of the app's log lines, so the lines
// before a hang or force-kill can be uploaded by the next launch.
//
// Layout: one `run-<ms>-<pid>.tail` (append-only, one line per entry:
// `<epoch>\t<L|D>\t<text>`) and `.json` (pid, account, clean exit, what was uploaded) per
// process. `L` lines came from a `Logger` (the live upload may have sent them already);
// `D` lines were written straight here (the hang watchdog) and are only sent from the file.
//
// Key decisions:
// - Everything runs on one private utility queue: callers (main included) only enqueue, and
//   the watchdog can write while the main thread is blocked. No fsync: a written page
//   survives the process being killed.
// - Lines are filtered and redacted (`DiagnosticsUploadFilter`) before they touch disk.
// - Bounded by line count and bytes; the file is rewritten only when it overshoots by a quarter.
//
// @coordinates-with: TailLogger.swift, DiagnosticsUploader.swift, MainThreadWatchdog.swift

import Foundation
import os
import UIKit

final class DiagnosticsTail: Sendable {
    struct Line: Sendable, Equatable {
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
    }

    private struct Meta: Codable {
        var pid: Int32
        var account: String?
        var cleanExit = false
        var sentThrough: Double = 0
        var directSentThrough: Double = 0
    }

    private struct State {
        var handle: FileHandle?
        var meta: Meta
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
            write(.init(date: entry.date, direct: false, text: text))
        }
    }

    /// A line that goes to the file only (not the OS log).
    func appendDirect(_ text: String, at date: Date = Date()) {
        queue.async { [self] in write(.init(date: date, direct: true, text: text)) }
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

    /// Lines of `run` up to these dates have been uploaded (or given up on).
    func markSent(run: String, through: Date?, directThrough: Date?) {
        queue.async { [self] in
            func advance(_ meta: inout Meta) {
                if let through { meta.sentThrough = max(meta.sentThrough, through.timeIntervalSince1970) }
                if let directThrough {
                    meta.directSentThrough = max(meta.directSentThrough, directThrough.timeIntervalSince1970)
                }
            }
            if run == runID {
                updateMeta(advance)
            } else if var meta = readMeta(run) {
                advance(&meta)
                writeMeta(meta, run)
                if load(run)?.unsent.isEmpty ?? true { remove(run) }
            }
        }
    }

    /// Nothing from earlier runs is to be sent (upload is off for the account, or it changed).
    func discardPreviousRuns() {
        queue.async { [self] in previousRunIDs().forEach(remove) }
    }

    /// An account boundary: nothing written up to `date` is ever sent.
    func discard(before date: Date) {
        queue.async { [self] in
            previousRunIDs().forEach(remove)
            updateMeta {
                $0.sentThrough = max($0.sentThrough, date.timeIntervalSince1970)
                $0.directSentThrough = max($0.directSentThrough, date.timeIntervalSince1970)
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

    private func updateMeta(_ change: (inout Meta) -> Void) {
        let meta = state.withLockUnchecked { state in
            change(&state.meta)
            return state.meta
        }
        writeMeta(meta, runID)
    }

    private static func encode(_ line: Line) -> Data {
        let text = DiagnosticsUploader.truncated(line.text, toBytes: DiagnosticsUploader.maxLineBytes)
            .replacingOccurrences(of: "\n", with: "\\n")
        return Data("\(line.date.timeIntervalSince1970)\t\(line.direct ? "D" : "L")\t\(text)\n".utf8)
    }

    private static func decode(_ data: Data) -> [Line] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { row in
            let parts = row.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            // A line cut off by the kill has fewer parts.
            guard parts.count == 3, let time = Double(parts[0]) else { return nil }
            return Line(date: Date(timeIntervalSince1970: time), direct: parts[1] == "D", text: String(parts[2]))
        }
    }

    private func load(_ run: String) -> PreviousRun? {
        guard let meta = readMeta(run), let data = try? Data(contentsOf: url(run, "tail")) else { return nil }
        let lines = Self.decode(data)
        guard let last = lines.map(\.date).max() else { return nil }
        let unsent = lines.filter {
            $0.date.timeIntervalSince1970 > ($0.direct ? meta.directSentThrough : meta.sentThrough)
        }
        return PreviousRun(id: run, pid: meta.pid, account: meta.account, cleanExit: meta.cleanExit,
                           lastDate: last, unsent: unsent)
    }

    private func write(_ line: Line) {
        let data = Self.encode(line)
        let overshoot = state.withLockUnchecked { state in
            do { try state.handle?.write(contentsOf: data) } catch { return false }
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
