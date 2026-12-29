// Purpose: Task 0159 — the reader's Back/Forward history, shared by the EPUB
// and PDF readers, and its per-book store. Every user-visible jump (link,
// contents, search, highlight/note, bookmark, go to page, a sync move…) pushes
// the place it left; ordinary page turns, in-chapter scrubbing, read aloud's
// follow-along and open-time restores do not. Each book's stacks are written to
// disk on every change, so they survive leaving the book, relaunch and
// force-quit.
//
// @coordinates-with: ReadiumLinkHistory.swift, ReaderLinkHistoryControls.swift,
//   ReadiumEPUBHost+JumpHistory.swift, PDFReaderContainerView+JumpHistory.swift

import Foundation
import Observation
import OSLog

/// A place the reader can return to. Two places are the same when going from
/// one to the other would not move the reader.
protocol ReaderHistoryPlace: Equatable {
    func isSamePlace(as other: Self) -> Bool
}

enum ReadiumHistoryDirection {
    case back, forward
}

/// Back and forward stacks, newest last, each capped at `capacity`.
struct ReaderJumpHistory<Place: ReaderHistoryPlace> {
    static var capacity: Int { 50 }

    private(set) var back: [Place] = []
    private(set) var forward: [Place] = []

    init() {}

    /// Restores saved stacks, keeping only the newest `capacity` of each.
    init(back: [Place], forward: [Place]) {
        self.back = Array(back.suffix(Self.capacity))
        self.forward = Array(forward.suffix(Self.capacity))
    }

    var isEmpty: Bool { back.isEmpty && forward.isEmpty }

    /// A new jump: `origin` goes on Back and Forward is cleared.
    mutating func recordJump(from origin: Place) {
        recordDeparture(from: origin, moving: .forward)
        forward.removeAll()
    }

    mutating func pop(_ direction: ReadiumHistoryDirection) -> Place? {
        switch direction {
        case .back: back.popLast()
        case .forward: forward.popLast()
        }
    }

    mutating func recordDeparture(from origin: Place, moving direction: ReadiumHistoryDirection) {
        switch direction {
        case .back: Self.append(origin, to: &forward)
        case .forward: Self.append(origin, to: &back)
        }
    }

    /// An origin at the place already on top is not pushed again (two links
    /// tapped on one page): stepping back would otherwise go nowhere.
    private static func append(_ origin: Place, to stack: inout [Place]) {
        if let top = stack.last, top.isSamePlace(as: origin) { return }
        stack.append(origin)
        if stack.count > capacity { stack.removeFirst(stack.count - capacity) }
    }
}

/// Why the reader is jumping. Decides whether the jump is recorded.
enum ReaderJumpSource: Sendable, Equatable {
    /// An internal link in the text.
    case link
    /// A contents (TOC) entry.
    case contents
    /// The progress scrubber released (recorded only across chapters).
    case scrubber
    /// Go to page / percentage.
    case goToPage
    /// A search result.
    case search
    /// A highlight, note or annotation in a list.
    case annotation
    /// A bookmark.
    case bookmark
    /// A position from another device (sync).
    case sync
    /// Read aloud's follow-along. It keeps its own `recordDeparture`.
    case readAloud
    /// Opening the book at its saved place.
    case restore
    /// Any other explicit jump (debug bridge, agent).
    case other

    /// Recorded whenever the reader actually moves.
    var recordsHistory: Bool {
        switch self {
        case .readAloud, .restore: false
        default: true
        }
    }

    var performanceOperation: ReaderPerformance.Operation {
        switch self {
        case .link: .link
        case .contents: .contents
        case .scrubber, .goToPage: .scrubber
        case .search: .search
        case .annotation, .bookmark: .annotation
        case .sync, .readAloud, .restore, .other: .jump
        }
    }
}

/// One book's saved history. Places are opaque strings (a Readium locator's
/// JSON, a PDF page index). `last` is where the reader was when the history
/// was last saved: a book reopened somewhere else (another device's position)
/// pushes it onto Back.
struct ReaderJumpHistoryRecord: Codable, Equatable, Sendable {
    static let maxPlaceBytes = 16_384

    var back: [String] = []
    var forward: [String] = []
    var last: String?

    /// Untrusted on read: oversized places are dropped and stacks capped.
    func bounded(capacity: Int = 50) -> ReaderJumpHistoryRecord {
        func ok(_ place: String) -> Bool { place.utf8.count <= Self.maxPlaceBytes }
        return ReaderJumpHistoryRecord(
            back: Array(back.filter(ok).suffix(capacity)),
            forward: Array(forward.filter(ok).suffix(capacity)),
            last: last.flatMap { ok($0) ? $0 : nil })
    }
}

/// Per-book files under Application Support (not Caches: the OS must not
/// purge them). Writes go through one serial queue, so they land in order.
struct ReaderJumpHistoryStore: Sendable {
    static let shared = ReaderJumpHistoryStore(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("JumpHistory", isDirectory: true))

    private static let queue = DispatchQueue(label: "shpindle.jumpHistory", qos: .utility)
    private static let maxFileBytes = 4_000_000

    let directory: URL?

    private func url(for key: String) -> URL? {
        let safe = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined().prefix(120)
        return directory?.appendingPathComponent("\(safe)-v1.json")
    }

    /// Waits for queued writes, then reads.
    func load(key: String) async -> ReaderJumpHistoryRecord? {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: loadNow(key: key)) }
        }
    }

    private func loadNow(key: String) -> ReaderJumpHistoryRecord? {
        // Bounded read: a corrupt huge file is rejected without loading it.
        guard let url = url(for: key), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maxFileBytes + 1),
              data.count <= Self.maxFileBytes,
              let record = try? JSONDecoder().decode(ReaderJumpHistoryRecord.self, from: data) else { return nil }
        return record.bounded()
    }

    func save(_ record: ReaderJumpHistoryRecord, key: String) {
        guard let url = url(for: key) else { return }
        Self.queue.async {
            guard let data = try? JSONEncoder().encode(record) else { return }
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                TailLogger(subsystem: "com.elialbert.shpindle", category: "JumpHistory")
                    .error("Could not save jump history: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    #if DEBUG
    /// UI tests start without saved history (`--reset-preferences`).
    func removeAllForTesting() {
        Self.queue.sync {
            guard let directory else { return }
            try? FileManager.default.removeItem(at: directory)
        }
    }
    #endif

    /// Resolves once every write queued before it has landed.
    func flushed() async {
        await withCheckedContinuation { continuation in Self.queue.async { continuation.resume() } }
    }
}

/// Saves one open book's history: the stacks on every change, the reader's
/// place (`last`) only with them and on `flush` (leaving the book, going to the
/// background), so page turns never write.
@MainActor
final class ReaderJumpHistoryPersister<Place: ReaderHistoryPlace> {
    let key: String
    private let store: ReaderJumpHistoryStore
    private let encode: (Place) -> String?
    private(set) var history: ReaderJumpHistory<Place>
    private var location: Place?
    /// Task 0247: while the book is visited from an Updates note nothing is written; the
    /// stacks and place are kept and written on the next flush after it is unpaused.
    var isPaused = false

    init(
        key: String, store: ReaderJumpHistoryStore, history: ReaderJumpHistory<Place> = .init(),
        encode: @escaping (Place) -> String?
    ) {
        self.key = key
        self.store = store
        self.history = history
        self.encode = encode
    }

    func historyChanged(_ history: ReaderJumpHistory<Place>) {
        self.history = history
        flush()
    }

    /// The reader's current place. Not written until the next change or flush.
    func noteLocation(_ place: Place) { location = place }

    func flush() {
        guard !isPaused else { return }
        store.save(ReaderJumpHistoryRecord(
            back: history.back.compactMap(encode),
            forward: history.forward.compactMap(encode),
            last: location.flatMap(encode)
        ), key: key)
    }

    /// The saved history for reopening: the stacks, plus the saved `last`
    /// pushed onto Back when the book opens at a position another device wrote
    /// (task 0159 §3). `openedFromSync` must come from the saved position's
    /// provenance: a position this device saved (page turns, a save still in
    /// flight) may differ from `last` without anyone having moved the reader.
    nonisolated static func restored(
        _ record: ReaderJumpHistoryRecord?, openingAt opening: Place?, openedFromSync: Bool,
        decode: (String) -> Place?
    ) -> ReaderJumpHistory<Place> {
        guard let record else { return ReaderJumpHistory() }
        var history = ReaderJumpHistory(
            back: record.back.compactMap(decode), forward: record.forward.compactMap(decode))
        if openedFromSync, let last = record.last.flatMap(decode), let opening,
           !last.isSamePlace(as: opening) {
            history.recordJump(from: last)
        }
        return history
    }
}

/// What the Back/Forward pills read. Both readers' histories conform.
@MainActor
protocol ReaderHistoryNavigating: AnyObject, Observable {
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
}

extension Int: ReaderHistoryPlace {
    func isSamePlace(as other: Int) -> Bool { self == other }
}
