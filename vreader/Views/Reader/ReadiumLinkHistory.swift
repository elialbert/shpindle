import Observation
import Foundation
import ReadiumShared

enum ReadiumHistoryDirection {
    case back, forward
}

struct ReadiumLinkHistory {
    private(set) var back: [ReadiumShared.Locator] = []
    private(set) var forward: [ReadiumShared.Locator] = []

    mutating func recordJump(from origin: ReadiumShared.Locator) {
        recordDeparture(from: origin, moving: .forward)
        forward.removeAll()
    }

    mutating func pop(_ direction: ReadiumHistoryDirection) -> ReadiumShared.Locator? {
        switch direction {
        case .back: back.popLast()
        case .forward: forward.popLast()
        }
    }

    mutating func recordDeparture(
        from origin: ReadiumShared.Locator, moving direction: ReadiumHistoryDirection
    ) {
        switch direction {
        case .back: Self.append(origin, to: &forward)
        case .forward: Self.append(origin, to: &back)
        }
    }

    private static func append(_ origin: ReadiumShared.Locator, to stack: inout [ReadiumShared.Locator]) {
        stack.append(origin)
        if stack.count > 50 { stack.removeFirst() }
    }
}

enum ReadiumJumpSource: Sendable {
    case link, contents, scrubber, other

    var performanceOperation: ReaderPerformance.Operation {
        switch self {
        case .link: .link
        case .contents: .contents
        case .scrubber: .scrubber
        case .other: .jump
        }
    }

    func tracks(from origin: ReadiumShared.Locator, to target: ReadiumShared.Locator) -> Bool {
        guard origin != target else { return false }
        switch self {
        case .link, .contents: return true
        case .scrubber: return origin.href != target.href
        case .other: return false
        }
    }
}

/// Follows an internal link: the origin is read before the link resolves, so a
/// page turn that finishes during the lookup cannot become the Back entry.
enum ReadiumLinkFollow {
    @MainActor
    static func follow(
        currentLocation: () -> ReadiumShared.Locator?,
        resolve: () async -> ReadiumShared.Locator?,
        jump: (_ target: ReadiumShared.Locator, _ origin: ReadiumShared.Locator?) async -> Bool
    ) async -> Bool {
        let origin = currentLocation()
        guard let target = await resolve() else { return false }
        return await jump(target, origin)
    }
}

@MainActor @Observable
final class ReadiumLinkHistoryRouter {
    private var history = ReadiumLinkHistory()
    private var activeOperation: UUID?
    /// Bumped by `reset`, so a jump still waiting for its turn is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
    var isNavigating: Bool { activeOperation != nil }

    func reset() {
        history = ReadiumLinkHistory()
        activeOperation = nil
        generation += 1
        resumeWaiters()
    }

    /// A jump or move requested while another is in flight waits its turn
    /// (in request order) instead of being dropped.
    func jump(
        from origin: ReadiumShared.Locator?, to target: ReadiumShared.Locator,
        source: ReadiumJumpSource, navigate: () async -> Bool
    ) async -> Bool {
        guard let operation = await begin() else { return false }
        defer { end(operation) }

        var next = history
        if let origin, source.tracks(from: origin, to: target) {
            next.recordJump(from: origin)
        }
        guard await navigate(), activeOperation == operation else { return false }
        history = next
        return true
    }

    /// Entries at `origin` itself are skipped (going there would not move the
    /// reader, and would push `origin` onto the other stack as a no-op entry).
    func move(
        _ direction: ReadiumHistoryDirection, from origin: ReadiumShared.Locator,
        resourceExists: (ReadiumShared.Locator) -> Bool,
        navigate: (ReadiumShared.Locator) async -> Bool
    ) async {
        guard let operation = await begin() else { return }
        defer { end(operation) }

        var next = history
        while let target = next.pop(direction) {
            if !resourceExists(target) || target.isSamePlace(as: origin) {
                history = next
                continue
            }
            guard await navigate(target), activeOperation == operation else { return }
            next.recordDeparture(from: origin, moving: direction)
            history = next
            return
        }
    }

    /// Waits until no operation is active, then claims it. Nil after a reset.
    private func begin() async -> UUID? {
        let started = generation
        while isNavigating {
            await withCheckedContinuation { idleWaiters.append($0) }
            guard generation == started else { return nil }
        }
        let operation = UUID()
        activeOperation = operation
        return operation
    }

    private func end(_ operation: UUID) {
        guard activeOperation == operation else { return }
        activeOperation = nil
        resumeWaiters()
    }

    private func resumeWaiters() {
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
    }
}

extension ReadiumShared.Locator {
    /// Same resource and position, ignoring text context and titles.
    func isSamePlace(as other: ReadiumShared.Locator) -> Bool {
        href.isEquivalentTo(other.href)
            && locations.progression == other.locations.progression
            && locations.position == other.locations.position
    }
}
