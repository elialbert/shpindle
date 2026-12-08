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

@MainActor @Observable
final class ReadiumLinkHistoryRouter {
    private var history = ReadiumLinkHistory()
    private var activeOperation: UUID?

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
    var isNavigating: Bool { activeOperation != nil }

    func reset() {
        history = ReadiumLinkHistory()
        activeOperation = nil
    }

    func jump(
        from origin: ReadiumShared.Locator?, to target: ReadiumShared.Locator,
        source: ReadiumJumpSource, navigate: () async -> Bool
    ) async -> Bool {
        guard !isNavigating else { return false }
        let operation = UUID()
        activeOperation = operation
        defer { if activeOperation == operation { activeOperation = nil } }

        var next = history
        if let origin, source.tracks(from: origin, to: target) {
            next.recordJump(from: origin)
        }
        guard await navigate(), activeOperation == operation else { return false }
        history = next
        return true
    }

    func move(
        _ direction: ReadiumHistoryDirection, from origin: ReadiumShared.Locator,
        resourceExists: (ReadiumShared.Locator) -> Bool,
        navigate: (ReadiumShared.Locator) async -> Bool
    ) async {
        guard !isNavigating else { return }
        let operation = UUID()
        activeOperation = operation
        defer { if activeOperation == operation { activeOperation = nil } }

        var next = history
        while let target = next.pop(direction) {
            if !resourceExists(target) {
                history = next
                continue
            }
            guard await navigate(target), activeOperation == operation else { return }
            next.recordDeparture(from: origin, moving: direction)
            history = next
            return
        }
    }
}
