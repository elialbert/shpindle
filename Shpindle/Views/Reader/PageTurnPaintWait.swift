// Purpose: Task 0206 — how an animated page turn waits for its new page to be
// drawn under the old page's snapshot before the slide reveals it.
//
// Key decisions:
// - Within a chapter the wait ends when the page draws its next frame
//   (`frame`), started as soon as Readium has moved so it overlaps the ink
//   probe. It used to be a flat 34 ms sleep after the probe.
// - Across a chapter edge Readium has already waited for the new spread to
//   draw (task 0179's non-animated slide), so the turn does not wait again.
// - A turn the host did not prepare (or whose page cannot tell) falls back to
//   the old 34 ms, so nothing reveals sooner than it used to without a signal.
// - Each wait is used once: the next turn starts from no preparation.
//
// @coordinates-with PageTurnDriver.swift, ReadiumEPUBHost+Navigation.swift

import Foundation

@MainActor
final class PageTurnPaintWait {
    /// The old flat wait: about two frames at 60 Hz.
    static let fallback: Duration = .milliseconds(34)

    private enum State {
        case unprepared
        case painted
        case waiting(Task<Void, Never>)
    }

    private var state = State.unprepared
    private let sleep: @MainActor (Duration) async -> Void

    init(sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// The page moved within its document: start waiting for its next frame
    /// now. `frame` returns false when the page could not be asked (then the
    /// fallback wait applies); it bounds its own wait otherwise.
    func begin(frame: @escaping @MainActor () async -> Bool) {
        cancelPending()
        let sleep = self.sleep
        state = .waiting(Task { @MainActor in
            if await frame() { return }
            guard !Task.isCancelled else { return }
            await sleep(Self.fallback)
        })
    }

    /// The navigator already waited for the new page to draw.
    func markPainted() {
        cancelPending()
        state = .painted
    }

    /// Waits as prepared for the turn that just ran, then resets.
    func wait() async {
        let current = state
        state = .unprepared
        switch current {
        case .painted:
            return
        case let .waiting(task):
            await task.value
        case .unprepared:
            await sleep(Self.fallback)
        }
    }

    private func cancelPending() {
        if case let .waiting(task) = state { task.cancel() }
        state = .unprepared
    }
}
