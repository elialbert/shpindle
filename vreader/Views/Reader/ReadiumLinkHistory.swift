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

    /// An origin at the place already on top is not pushed again (two links
    /// tapped on one page): stepping back would otherwise go nowhere.
    private static func append(_ origin: ReadiumShared.Locator, to stack: inout [ReadiumShared.Locator]) {
        if let top = stack.last, top.isSamePlace(as: origin) { return }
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

/// Identifies one link tap, in tap order. A tap whose link resolved after an
/// earlier tap's supersedes it: the earlier jump is dropped if it has not
/// started, so the last tap wins.
struct ReadiumLinkTap: Sendable, Equatable {
    fileprivate let sequence: UInt64
}

/// Follows an internal link. The origin is read synchronously, before the
/// task is scheduled and before the link resolves, so a page turn that
/// finishes in between cannot become the Back entry. The tap is numbered at
/// the same moment, so a later tap supersedes it even if it resolves first.
enum ReadiumLinkFollow {
    @MainActor @discardableResult
    static func start(
        history: ReadiumLinkHistoryRouter? = nil,
        currentLocation: () -> ReadiumShared.Locator?,
        resolve: @escaping @MainActor @Sendable () async -> ReadiumShared.Locator?,
        jump: @escaping @MainActor @Sendable (
            _ target: ReadiumShared.Locator, _ origin: ReadiumShared.Locator?, _ tap: ReadiumLinkTap?
        ) async -> Bool
    ) -> Task<Bool, Never> {
        let origin = currentLocation()
        let tap = history?.linkTapped()
        return Task { @MainActor in
            guard let target = await resolve() else { return false }
            if let tap { history?.linkResolved(tap) }
            return await jump(target, origin, tap)
        }
    }
}

@MainActor @Observable
final class ReadiumLinkHistoryRouter {
    private var history = ReadiumLinkHistory()
    private var activeOperation: UUID?
    /// Operations waiting their turn, oldest first. Each is handed the active
    /// slot directly when the one before it ends, so a later caller cannot
    /// overtake it; `reset` drops them all.
    @ObservationIgnored private var waiters: [(operation: UUID, turn: CheckedContinuation<Bool, Never>)] = []
    @ObservationIgnored private var lastTap: UInt64 = 0
    @ObservationIgnored private var newestResolvedTap: UInt64 = 0

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
    var isNavigating: Bool { activeOperation != nil }

    func reset() {
        history = ReadiumLinkHistory()
        activeOperation = nil
        let dropped = waiters
        waiters = []
        dropped.forEach { $0.turn.resume(returning: false) }
    }

    /// Numbers a link tap at the moment it happens.
    func linkTapped() -> ReadiumLinkTap {
        lastTap += 1
        return ReadiumLinkTap(sequence: lastTap)
    }

    /// The tap's link resolved: any earlier tap still waiting is superseded.
    /// A tap whose link never resolves supersedes nothing.
    func linkResolved(_ tap: ReadiumLinkTap) {
        newestResolvedTap = max(newestResolvedTap, tap.sequence)
    }

    /// A jump or move requested while another is in flight waits its turn
    /// (in request order) instead of being dropped. A link jump (`tap`) that a
    /// newer resolved tap superseded while it waited is dropped instead, so
    /// the last tap wins.
    func jump(
        from origin: ReadiumShared.Locator?, to target: ReadiumShared.Locator,
        source: ReadiumJumpSource, tap: ReadiumLinkTap? = nil, navigate: () async -> Bool
    ) async -> Bool {
        guard let operation = await begin() else { return false }
        defer { end(operation) }
        if let tap, tap.sequence < newestResolvedTap { return false }

        var next = history
        if let origin, source.tracks(from: origin, to: target) {
            next.recordJump(from: origin)
        }
        guard await navigate(), activeOperation == operation else { return false }
        history = next
        return true
    }

    /// Task 0126: records a move made outside `jump` (read aloud's follow-along
    /// leaving the page reading started on), so Back returns to `origin`.
    func recordDeparture(from origin: ReadiumShared.Locator) {
        history.recordJump(from: origin)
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

    /// Claims the active slot, waiting behind earlier operations in request
    /// order. Nil if a reset dropped it while it waited, including after the
    /// slot was handed to it but before it resumed.
    private func begin() async -> UUID? {
        let operation = UUID()
        guard isNavigating || !waiters.isEmpty else {
            activeOperation = operation
            return operation
        }
        let granted = await withCheckedContinuation { waiters.append((operation, $0)) }
        // `end` hands the slot over before this resumes; a reset in between
        // revokes it, so ownership is checked again here.
        return granted && activeOperation == operation ? operation : nil
    }

    private func end(_ operation: UUID) {
        guard activeOperation == operation else { return }
        guard !waiters.isEmpty else {
            activeOperation = nil
            return
        }
        let next = waiters.removeFirst()
        activeOperation = next.operation
        next.turn.resume(returning: true)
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
