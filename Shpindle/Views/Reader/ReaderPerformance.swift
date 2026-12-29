import Foundation
import OSLog
import QuartzCore

/// Timings only. The export has no titles, locators, fingerprints or timestamps.
@MainActor
final class ReaderPerformance {
    enum Operation: String, Encodable {
        case openCold, openSame, openDifferent
        /// Task 0205: a launch reopening the book left open (after a kill).
        case openRestore
        case tapForward, tapBackward, swipeForward, swipeBackward
        case chapterTapForward, chapterTapBackward, chapterSwipeForward, chapterSwipeBackward
        case contents, search, annotation, scrubber, scrubberDrag, link, jump
        case fontSize, theme, preferences, rotation, foreground, backgroundSave, positionSave, inkSync
        case selectionMenu
        /// Task 0205: the app's footprint at a moment (`ReaderMemoryMarks`): MB, not ms.
        case memory
        #if DEBUG
        case webDocument, webDocumentOnOpen
        /// Task 0202: one content-anchor round trip; phase key = the turn it followed (`tapForward`, ...).
        case anchorRoundTrip
        /// Task 0178: a neighbour spread loaded during an open (phase key `next1`, `prev1`, ...: ms since the tap).
        case neighbourLoad
        #endif
    }

    struct Sample: Encodable, Sendable {
        let operation: Operation
        let bookBytes: Int64?
        let chapters: Int?
        let completed: Bool
        let totalMs: Double
        let mainCPUMs: Double
        let phasesMs: [String: Double]
    }

    private static let signposter = OSSignposter(subsystem: "com.elialbert.shpindle", category: "ReaderPerformance")
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ReaderPerformance")
    static let capacity = 200
    /// Task 0188: every finished sample also goes here while uploads may happen.
    nonisolated static let uploadBuffer = PerformanceUploadBuffer()
    private static var samples: [Sample] = []
    private static var next = 0
    private static var appearanceInput: (operation: Operation, at: CFTimeInterval, commit: CFTimeInterval)?

    static var bookBytes: Int64?
    static var chapters: Int?
    static var launchStarted: CFTimeInterval?
    static var launchCPU: UInt64?
    static var libraryReadyMs: Double?
    static var libraryMainCPUMs: Double?
    static var touchDown: CFTimeInterval?
    static var touchUp: CFTimeInterval?

    private let start = CACurrentMediaTime()
    private let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    private let bookBytes: Int64?
    var chapterCount: Int?
    private var interval: OSSignpostIntervalState?
    private var signpostID: OSSignpostID?
    private var phases: [String: Double] = [:]
    private(set) var operation: Operation
    private var finished = false

    init(_ operation: Operation, includesBook: Bool = true) {
        self.operation = operation
        bookBytes = includesBook ? Self.bookBytes : nil
        chapterCount = includesBook ? Self.chapters : nil
        if Self.signposter.isEnabled {
            let id = Self.signposter.makeSignpostID()
            signpostID = id
            interval = Self.signposter.beginInterval("Reader operation", id: id,
                                                    "\(operation.rawValue, privacy: .public)")
        }
    }

    func mark(_ phase: StaticString) {
        markPhase(String(describing: phase))
    }

    private func markPhase(_ key: String) {
        guard !finished else { return }
        guard phases[key] == nil else { return }
        phases[key] = elapsedMs
        if let signpostID {
            Self.signposter.emitEvent("Reader phase", id: signpostID, "\(key, privacy: .public)")
        }
    }

    func metric(_ name: StaticString, ms: Double?) {
        guard let ms, ms.isFinite, ms >= 0, !finished else { return }
        phases[String(describing: name)] = ms
    }

    func input(at timestamp: CFTimeInterval?) {
        guard let timestamp else { return }
        let seconds = start - timestamp
        guard (0..<1).contains(seconds) else { return }
        metric("inputToHandler", ms: seconds * 1000)
    }

    /// Records named timings computed elsewhere (task 0090's selection menu).
    func record(_ metrics: [String: Double]) {
        guard !finished else { return }
        for (name, ms) in metrics where ms.isFinite && ms >= 0 { phases[name] = ms }
    }

    func accumulate(_ name: StaticString, ms: Double) {
        guard ms.isFinite, ms >= 0, !finished else { return }
        phases[String(describing: name), default: 0] += ms
    }

    #if DEBUG
    /// Task 0202: the latest page turn, which the next location update's anchor round trip belongs to.
    static var lastTurn: ReaderPerformance?

    static func recordAnchorRoundTrip(ms: Double) {
        guard let kind = lastTurn?.operation.rawValue else { return }
        let sample = ReaderPerformance(.anchorRoundTrip, includesBook: false)
        sample.record([kind: ms])
        sample.finish()
    }

    static func resetSamples() { samples = []; next = 0 }

    func offset(for phase: String) -> Double? { phases[phase] }
    #endif

    var elapsedMs: Double { (CACurrentMediaTime() - start) * 1000 }

    func classifyChapterTurn() {
        switch operation {
        case .tapForward: operation = .chapterTapForward
        case .tapBackward: operation = .chapterTapBackward
        case .swipeForward: operation = .chapterSwipeForward
        case .swipeBackward: operation = .chapterSwipeBackward
        default: break
        }
    }

    func finish(completed: Bool = true) {
        guard !finished else { return }
        finished = true
        #if DEBUG
        if Self.isBenchmarking {
            phases["longestMainRunLoopTurn"] = MainRunLoopTrace.longest(since: start)
        }
        #endif
        let sample = Sample(
            operation: operation, bookBytes: bookBytes, chapters: chapterCount,
            completed: completed, totalMs: elapsedMs,
            mainCPUMs: Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1_000_000,
            phasesMs: phases
        )
        if let interval {
            Self.signposter.endInterval("Reader operation", interval, "\(self.operation.rawValue, privacy: .public)")
            self.interval = nil
        }
        if Self.samples.count < Self.capacity {
            Self.samples.append(sample)
        } else {
            Self.samples[Self.next] = sample
        }
        Self.next = (Self.next + 1) % Self.capacity
        Self.uploadBuffer.append(sample)
        if Self.logger.isEnabled(type: .debug), let line = Self.encode(sample) {
            Self.logger.debug("\(line, privacy: .public)")
        }
        #if DEBUG
        Self.writeBenchmark(sample)
        #endif
        if Self.pageTurns.contains(operation) { ReaderMemoryMarks.noteTurn() }
    }

    private static let pageTurns: Set<Operation> = [
        .tapForward, .tapBackward, .swipeForward, .swipeBackward,
        .chapterTapForward, .chapterTapBackward, .chapterSwipeForward, .chapterSwipeBackward,
    ]

    static func noteAppearance(_ operation: Operation, inputAt: CFTimeInterval) {
        appearanceInput = (operation, inputAt, CACurrentMediaTime())
    }

    func recordAppearanceInput() {
        guard let input = Self.appearanceInput, input.operation == operation,
              start - input.commit < 1 else { return }
        Self.appearanceInput = nil
        metric("settingsInputToSubmit", ms: (start - input.at) * 1000)
        metric("settingsDebounce", ms: (input.commit - input.at) * 1000)
    }

    /// Task 0190: the ring's samples, oldest first (for a problem report).
    static func recentSamples() -> [Sample] {
        samples.count == capacity ? Array(samples[next...] + samples[..<next]) : samples
    }

    static func exportText() -> String {
        let ordered = samples.count == capacity ? Array(samples[next...] + samples[..<next]) : samples
        return ordered.compactMap(encode).joined(separator: "\n")
    }

    nonisolated static func encode(_ sample: Sample) -> String? {
        guard let data = try? JSONEncoder().encode(sample) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    #if DEBUG
    private static let benchmarkURL = ProcessInfo.processInfo.environment["SHPINDLE_PERF_LOG"]
        .map { URL(fileURLWithPath: $0) }

    static var isBenchmarking: Bool { benchmarkURL != nil }

    // The opt-in Readium checkout instrumentation posts synchronously on the
    // main actor, where it observes positions and the initial spread.
    static let readiumOpenObserver = NotificationCenter.default.addObserver(
        forName: Notification.Name("ShpindleReadiumOpenPhase"), object: nil, queue: nil
    ) { notification in
        guard let phase = notification.object as? String else { return }
        MainActor.assumeIsolated {
            ReaderOpenTrace.performance?.markPhase(phase)
        }
    }

    /// Task 0178: Readium (DEBUG) posts each neighbour spread it finishes
    /// loading; the open's own neighbours become `neighbourLoad` samples.
    static let readiumNeighbourObserver = NotificationCenter.default.addObserver(
        forName: Notification.Name("ShpindleReadiumNeighbourLoaded"), object: nil, queue: nil
    ) { notification in
        guard let offset = notification.userInfo?["offset"] as? Int,
              notification.userInfo?["initial"] as? Bool == true else { return }
        MainActor.assumeIsolated {
            guard let tappedAt = ReaderOpenTrace.tappedAt else { return }
            let trace = ReaderPerformance(.neighbourLoad)
            let name = offset > 0 ? "next\(offset)" : "prev\(-offset)"
            trace.record([name: (CACurrentMediaTime() - tappedAt) * 1000])
            trace.finish()
        }
    }

    private static func writeBenchmark(_ sample: Sample) {
        guard let url = benchmarkURL, let line = encode(sample) else { return }
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
    #endif
}
