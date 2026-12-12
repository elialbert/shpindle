// Purpose: Task 0088 — what the Settings "Copy Logs" / "Copy performance log"
// rows do and say. An empty log used to copy nothing (or a bare header) and
// still read "Copied", so the tap looked like it did nothing.
//
// @coordinates-with: SettingsView.swift

import Foundation

/// The result of one copy-log tap, shown in the row's title.
enum LogCopyFeedback: Equatable {
    case idle
    case copied
    case empty

    /// Copies `text` through `write` when the log has lines; an empty log leaves
    /// the pasteboard alone and says so.
    static func copy(_ text: String, hasLines: Bool, write: (String) -> Void) -> LogCopyFeedback {
        guard hasLines, !text.isEmpty else { return .empty }
        write(text)
        return .copied
    }

    /// The row title for this state; `idle` and `copied` come from the row.
    func title(idle: String, copied: String) -> String {
        switch self {
        case .idle: return idle
        case .copied: return copied
        case .empty: return "No log lines yet"
        }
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

    func restart(_ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        let delay = delay
        task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    /// Resolves once the pending reset (if any) has finished or been cancelled.
    func settled() async { await task?.value }
}
