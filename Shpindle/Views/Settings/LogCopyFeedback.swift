// Purpose: Task 0088 — what the Settings "Copy Logs" / "Copy performance log"
// rows do and say. An empty log used to copy nothing (or a bare header) and
// still read "Copied", so the tap looked like it did nothing.
//
// @coordinates-with: SettingsView.swift

import Foundation

/// The result of one copy-log tap, shown in the row's title.
enum LogCopyFeedback: Equatable {
    case idle
    /// The read is running; shown at once so the tap visibly did something.
    case copying
    case copied(lines: Int)
    case empty
    /// The log could not be read; the reason is shown instead of a silent no-op.
    case failed(String)

    /// Copies `text` through `write` when the log has lines; an empty log leaves
    /// the pasteboard alone and says so.
    static func copy(_ text: String, lineCount: Int, write: (String) -> Void) -> LogCopyFeedback {
        guard lineCount > 0, !text.isEmpty else { return .empty }
        write(text)
        return .copied(lines: lineCount)
    }

    /// The row title for this state; `idle` and `copied` come from the row.
    func title(idle: String, copied: String) -> String {
        switch self {
        case .idle: return idle
        case .copying: return "Copying…"
        case .copied(let lines): return "\(copied) (\(lines) \(lines == 1 ? "line" : "lines"))"
        case .empty: return "No log lines yet"
        case .failed(let reason): return "Couldn't read logs: \(reason)"
        }
    }

    /// How long the row keeps this result before returning to idle.
    var resetDelay: Duration {
        if case .failed = self { return .seconds(6) }
        return .seconds(3)
    }
}

/// What the Copy Logs row does on a tap: read the log, then copy it.
@MainActor
enum CopyLogsAction {
    static func run(store: DiagnosticsLogStore, write: (String) -> Void) async -> LogCopyFeedback {
        await store.load()
        if let reason = store.loadError { return .failed(reason) }
        return LogCopyFeedback.copy(
            store.exportText(), lineCount: store.entries.count, write: write)
    }
}

/// The "back to idle" timer behind a copy row. Restarting it cancels the
/// pending reset, so a second tap within the delay is not reset early by the
/// first one (task 0113).
@MainActor
final class CopyResetTimer {
    private var task: Task<Void, Never>?
    private let delay: Duration

    init(delay: Duration = .seconds(2)) { self.delay = delay }

    func restart(after override: Duration? = nil, _ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        let delay = override ?? delay
        task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    /// Drops the pending reset (a new tap started before it fired).
    func cancel() { task?.cancel() }

    /// Resolves once the pending reset (if any) has finished or been cancelled.
    func settled() async { await task?.value }
}
