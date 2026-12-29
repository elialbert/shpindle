// Purpose: Task 0242 — position telemetry for stray page turns. `[NOTICE]` lines in the
// `PositionTrace` log category (they flow through the diagnostics upload) say where the
// reader is on close / background / foreground / open, and give one `turn` line per page
// or chapter turn with its source (tap x,y, swipe, selection drag, programmatic, unknown).
//
// Line formats (key=value; `top` is the first ~8 words of the page, `?` when unavailable or
// the probe took over 50 ms, `-` when the next turn came before the page settled):
//   snap ev=<open|restore|foreground|background|terminate|close> book=<8> fmt=epub
//        href=<href> prog=<0.123456> total=<0.123456> pos=<n|?> top="<words>" app=<state>
//        [saved.prog=<..> saved.total=<..> (restore: the position it was asked to restore)]
//   snap ev=<..> book=<8> fmt=pdf page=<n>/<count> total=<..> app=<state>
//   turn src=<source> [x=<0..1> y=<0..1> | v=<pt/s> | stack=<tag>] book=<8> fmt=<epub|pdf>
//        from.href=.. from.prog=.. from.total=.. from.top=".." to.href=.. to.prog=.. to.total=..
//        to.top=".." app=<state>   (PDF: from.page=.. to.page=..)
//   (0247) lines made while a book is visited from an Updates note end with ` visit=1`;
//   snap ev=visit-start|visit-end carry the place saved before the visit (visit-end adds
//   end=<back|close|promoted> turns=<n>).
//   tap-ignored edge=<left|right> x=<0..1> y=<0..1>   (0244: edge-strip tap swallowed, no turn)
//   tap-ignored reason=inactive x=<0..1> y=<0..1>     (0250: tap while the app was not active)
//   anchor-mismatch anchorPage=<n> page=<n>   (0252: a content anchor read on another page than
//   the location's was dropped; pages of the chapter, 1-based. One line per read: up to three
//   for one location.)
//   turn-revert-repaired from=<n> to=<n> src=<turn|rotate|reflow>   (0253: WebKit put an older
//   scroll offset back after a turn or jump, a width change or another relayout, and the page
//   was returned to `to`; pages of the chapter, 1-based.)
// Sources: tap-next, tap-prev, swipe-forward, swipe-backward, swipe-backout, selection-drag,
// prog-<contents|link|scrubber|goToPage|search|annotation|bookmark|sync|readAloud|restore|other>,
// unknown (with `stack=`).
//
// Key decisions:
// - Logs only. Producers leave an `Intent` (the source) just before the page moves; the
//   relocation that follows takes it. A relocation with no intent is `unknown`: those are
//   the lines the telemetry is for.
// - Top words are read after the page settles, off the turn path, with a 50 ms limit.
// - `sink` lets tests read the lines; production writes to os_log at notice level, public
//   (a private string would be redacted on upload).
//
// @coordinates-with: ReadiumReaderCoordinator+PositionTrace.swift, PageTurnDriver.swift,
//   ReaderTapZoneRouter.swift, PDFReaderContainerView.swift, PDFViewBridge.swift

import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

@MainActor
enum PositionTrace {
    static let log = TailLogger(subsystem: "com.elialbert.shpindle", category: "PositionTrace")
    /// Receives every line (tests). Lines always go to the log as well.
    static var sink: (@MainActor (String) -> Void)?
    /// Overridable in tests.
    static var appState: @MainActor () -> String = {
        #if canImport(UIKit)
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
        #else
        return "unknown"
        #endif
    }
    static var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// The most words of page text a line carries, and the time the probe may take.
    static let wordCount = 8
    static let probeLimitNanoseconds: UInt64 = 50_000_000
    /// How long an intent waits for its relocation.
    static let intentLifetime: TimeInterval = 3
    /// How long a tap's touch point is attributed to the page-turn intent that follows.
    static let touchLifetime: TimeInterval = 0.5

    static func emit(_ line: String) {
        log.notice("\(line, privacy: .public)")
        sink?(line)
    }

    // MARK: - Sources

    enum Source: Equatable {
        case tap(forward: Bool, x: Double?, y: Double?)
        case swipe(forward: Bool, velocity: Double)
        case swipeBackout
        case selectionDrag
        case programmatic(String)
        case unknown(stack: String)

        var fields: String {
            switch self {
            case let .tap(forward, x, y):
                var out = forward ? "src=tap-next" : "src=tap-prev"
                if let x, let y { out += String(format: " x=%.3f y=%.3f", x, y) }
                return out
            case let .swipe(forward, velocity):
                return String(format: "src=swipe-%@ v=%.0f", forward ? "forward" : "backward", velocity)
            case .swipeBackout: return "src=swipe-backout"
            case .selectionDrag: return "src=selection-drag"
            case let .programmatic(name): return "src=prog-\(name)"
            case let .unknown(stack): return "src=unknown stack=\(stack)"
            }
        }
    }

    private static var intent: (source: Source, at: TimeInterval)?
    private static var touch: (x: Double, y: Double, at: TimeInterval)?

    /// A tap's place on the screen as fractions, seen just before the router acts on it.
    static func noteTouch(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return }
        touch = (x, y, now())
    }

    enum TapIgnoredReason {
        /// 0244: in the edge strip (`left` / `right`).
        case edge(String)
        /// 0250: delivered while the app was not active.
        case inactive

        var field: String {
            switch self {
            case let .edge(edge): "edge=\(edge)"
            case .inactive: "reason=inactive"
            }
        }
    }

    /// A tap was swallowed (no turn, no chrome toggle).
    /// Line: `tap-ignored <edge=left|edge=right|reason=inactive> x=<0..1> y=<0..1>`.
    static func noteTapIgnored(_ why: TapIgnoredReason, x: Double, y: Double) {
        #if DEBUG
        ReaderRenderRecorder.tapIgnored(why.field)
        #endif
        emit(String(format: "tap-ignored %@ x=%.3f y=%.3f", why.field, min(max(x, 0), 1), min(max(y, 0), 1)))
    }

    /// Task 0252: a content anchor was read on another page (0-based) than its location's.
    static func noteAnchorMismatch(anchorPage: Int, page: Int) {
        emit("anchor-mismatch anchorPage=\(anchorPage + 1) page=\(page + 1)")
    }

    /// Task 0253: the page (0-based) an older scroll offset had replaced was put back.
    static func noteRevertRepaired(from: Int, to: Int, source: String) {
        emit("turn-revert-repaired from=\(from + 1) to=\(to + 1) src=\(source)")
    }

    /// The tap router turned a page: the tap's own touch point, if it was just seen.
    static func noteTap(forward: Bool) {
        let point = touch.flatMap { now() - $0.at < touchLifetime ? $0 : nil }
        touch = nil
        noteIntent(.tap(forward: forward, x: point?.x, y: point?.y))
    }

    /// Counts producer inputs; a turn whose count moved before its words were read has a page
    /// that may already be moving again, so its words are not trusted.
    private(set) static var inputCount = 0

    static func noteIntent(_ source: Source) {
        inputCount += 1
        intent = (source, now())
    }

    static func clearIntent() { intent = nil }

    /// Whether an intent was left in the last `age` seconds (a producer upstream named the turn).
    static func hasIntent(within age: TimeInterval) -> Bool {
        guard let intent else { return false }
        return now() - intent.at < age
    }

    /// The source of the relocation that just arrived; nil intents become `unknown`.
    static func takeSource(unknownStack: @autoclosure () -> String = stackTag()) -> Source {
        defer { intent = nil }
        if let intent, now() - intent.at < intentLifetime { return intent.source }
        return .unknown(stack: unknownStack())
    }

    /// A page-turn command (`.readerNextPage` / `.readerPreviousPage`, from the tap overlay,
    /// a hardware key, the debug bridge) with no producer intent just before: someone asked
    /// for it, so it is `prog-pageCommand`, not `unknown`. Skipped when a producer named it.
    static func noteCommandTurn() {
        guard !hasIntent(within: 0.25) else { return }
        noteIntent(.programmatic("pageCommand"))
    }

    /// The turn driver is about to move the page: keep a producer's intent alive (a slow
    /// swipe can outlive `intentLifetime`), or name the turn when nothing did.
    static func refreshIntentForDriverTurn() {
        if let current = intent, now() - current.at < intentLifetime {
            intent = (current.source, now())
        } else {
            noteIntent(.programmatic("pageTurnDriver"))
        }
    }

    /// Up to four app-code frames, as `Symbol<Symbol`. Only the unknown path pays for it.
    static func stackTag() -> String {
        typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
        let demangle: Demangle? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle")
            .map { unsafeBitCast($0, to: Demangle.self) }
        var out: [String] = []
        for frame in Thread.callStackSymbols {
            let parts = frame.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 4 else { continue }
            var name = String(parts[3])
            guard !name.hasPrefix("0x") else { continue }
            if let demangle, let raw = demangle(name, name.utf8.count, nil, nil, 0) {
                name = String(cString: raw)
                free(raw)
            }
            if name.contains("PositionTrace") || name.contains("positionTrace") { continue }
            if let paren = name.firstIndex(of: "(") { name = String(name[..<paren]) }
            name = name.replacingOccurrences(of: "Shpindle.", with: "")
            out.append(String(name.prefix(40)))
            if out.count == 4 { break }
        }
        return out.joined(separator: "<")
    }

    // MARK: - Formatting

    /// A place in the book.
    struct Spot: Equatable {
        var href: String?
        var progression: Double?
        var totalProgression: Double?
        var position: Int?
        /// PDF page, 1-based, and the page count.
        var page: Int?
        var pageCount: Int?
        var top: String?
    }

    static func shortBook(_ fingerprintKey: String) -> String {
        String(fingerprintKey.filter { $0.isLetter || $0.isNumber }.suffix(8))
    }

    static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "?" }
        return String(format: "%.6f", value)
    }

    /// The first words of `text`, on one line, without quotes (they delimit the field).
    static func words(_ text: String?) -> String? {
        guard let text else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace).prefix(wordCount)
        guard !words.isEmpty else { return nil }
        return words.joined(separator: " ").replacingOccurrences(of: "\"", with: "'")
    }

    private static func quoted(_ top: String?, missing: String = "?") -> String { "\"\(top ?? missing)\"" }

    static func spotFields(_ spot: Spot, prefix: String = "", missingTop: String = "?") -> String {
        if let page = spot.page {
            return "\(prefix)page=\(page)\(spot.pageCount.map { "/\($0)" } ?? "") \(prefix)total=\(number(spot.totalProgression))"
        }
        return "\(prefix)href=\(spot.href ?? "?") \(prefix)prog=\(number(spot.progression)) "
            + "\(prefix)total=\(number(spot.totalProgression)) "
            + "\(prefix)top=\(quoted(spot.top, missing: missingTop))"
    }

    static func snapshotLine(
        event: String, book: String, spot: Spot, saved: Spot? = nil,
        visit: Bool? = nil
    ) -> String {
        let visit = visit ?? ReaderVisit.shared.isActive(book)
        let format = spot.page != nil ? "pdf" : "epub"
        var line = "snap ev=\(event) book=\(shortBook(book)) fmt=\(format) "
        if spot.page != nil {
            line += spotFields(spot)
        } else {
            line += "href=\(spot.href ?? "?") prog=\(number(spot.progression)) total=\(number(spot.totalProgression)) "
                + "pos=\(spot.position.map(String.init) ?? "?") top=\(quoted(spot.top))"
        }
        if let saved {
            line += " saved.prog=\(number(saved.progression)) saved.total=\(number(saved.totalProgression))"
        }
        return line + " app=\(appState())" + (visit ? " visit=1" : "")
    }

    static func turnLine(
        source: Source, book: String, from: Spot?, to: Spot, settled: Bool, app: String? = nil,
        visit: Bool? = nil
    ) -> String {
        let visit = visit ?? ReaderVisit.shared.isActive(book)
        let format = to.page != nil ? "pdf" : "epub"
        let from = from ?? Spot()
        var line = "turn \(source.fields) book=\(shortBook(book)) fmt=\(format) "
        if to.page != nil {
            line += "from.page=\(from.page.map(String.init) ?? "?") to.page=\(to.page.map(String.init) ?? "?") "
            line += "from.total=\(number(from.totalProgression)) to.total=\(number(to.totalProgression))"
        } else {
            line += spotFields(from, prefix: "from.") + " "
            line += spotFields(to, prefix: "to.", missingTop: settled ? "?" : "-")
        }
        return line + " app=\(app ?? appState())" + (visit ? " visit=1" : "")
    }
}
