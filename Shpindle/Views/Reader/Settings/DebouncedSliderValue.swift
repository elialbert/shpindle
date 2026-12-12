// Purpose: Holds a slider's in-drag value and applies it only after the drag
// pauses, so each tick does not re-layout the book.
//
// @coordinates-with: ReaderSettingsPanel.swift, SettingsSliderRow.swift

import Foundation
import Observation

@MainActor
@Observable
final class DebouncedSliderValue {
    typealias Wait = @Sendable () async throws -> Void

    /// The not-yet-applied value; the slider shows this while it exists.
    private(set) var draft: CGFloat?
    @ObservationIgnored private var apply: ((CGFloat) -> Void)?
    @ObservationIgnored private var timer: Task<Void, Never>?
    private let wait: Wait

    init(wait: @escaping Wait = { try await Task.sleep(for: .milliseconds(250)) }) {
        self.wait = wait
    }

    /// Records `value` and restarts the quiet period.
    @discardableResult
    func set(_ value: CGFloat, apply: @escaping (CGFloat) -> Void) -> Task<Void, Never> {
        draft = value
        self.apply = apply
        timer?.cancel()
        let task = Task { [weak self, wait] in
            do { try await wait() } catch { return }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
        timer = task
        return task
    }

    /// Applies a pending value now. Returns false when nothing was pending.
    @discardableResult
    func flush() -> Bool {
        timer?.cancel()
        guard let draft, let apply else { return false }
        self.draft = nil
        self.apply = nil
        apply(draft)
        return true
    }

    /// Drops a pending value without applying it.
    func discard() {
        timer?.cancel()
        draft = nil
        apply = nil
    }
}
