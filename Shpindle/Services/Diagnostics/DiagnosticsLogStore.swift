import Foundation
import Observation

@MainActor
@Observable
final class DiagnosticsLogStore {
    static let captureScopeLabel = "this session"

    /// Entries currently held (oldest→newest), already bounded.
    private(set) var entries: [DiagnosticsLogEntry] = []
    /// True once a load has completed at least once (drives an empty-vs-unloaded
    /// distinction for the viewer).
    private(set) var hasLoaded = false
    /// Why the last load failed (nil when it succeeded). A failure is not the
    /// same as an empty log, and the UI says which it was.
    private(set) var loadError: String?

    private let source: DiagnosticsLogSource
    private let maxEntries: Int

    init(source: DiagnosticsLogSource = OSLogDiagnosticsSource(), maxEntries: Int = 2000) {
        self.source = source
        self.maxEntries = max(1, maxEntries)
    }

    /// Loads recent entries. A throwing source yields an empty list and sets
    /// `loadError` (never a crash). `since` bounds the time window.
    func load(since: Date? = nil, limit: Int? = nil) async {
        // Gate-4 Medium: clamp to a non-negative cap — a negative `limit` would
        // reach `Array.suffix(_:)` in the source and trap.
        let cap = max(0, min(limit ?? maxEntries, maxEntries))
        var fetched: [DiagnosticsLogEntry] = []
        do {
            fetched = try await source.recentEntries(since: since, limit: cap)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        entries = fetched.count > maxEntries ? Array(fetched.suffix(maxEntries)) : fetched
        hasLoaded = true
    }

    /// Formats the captured entries and redacts every message.
    func exportText() -> String {
        let rows = entries
        var lines = ["Shpindle diagnostics — \(rows.count) entr\(rows.count == 1 ? "y" : "ies") (\(Self.captureScopeLabel))"]
        let fmt = ISO8601DateFormatter()
        for e in rows {
            lines.append("\(fmt.string(from: e.date)) \(Self.lineBody(e))")
        }
        return lines.joined(separator: "\n")
    }

    /// `[LEVEL] (category) message`, redacted: the text of an export line after its
    /// timestamp. The diagnostics upload (task 0188) sends exactly this as a line's `text`.
    nonisolated static func lineBody(_ e: DiagnosticsLogEntry) -> String {
        let cat = e.category.isEmpty ? "" : " (\(e.category))"
        return "[\(e.level.exportTag)]\(cat) \(DiagnosticsRedactor.redact(e.message))"
    }
}
