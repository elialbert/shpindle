import Testing
import ReadiumShared
@testable import vreader

@MainActor
struct ReadiumLinkHistoryTests {
    private func locator(_ href: String, progression: Double) -> ReadiumShared.Locator {
        .init(href: AnyURL(string: href)!, mediaType: .xhtml,
              locations: .init(progression: progression))
    }

    @Test func traversalPreservesExactLocatorsAndNewJumpClearsForward() {
        let start = locator("chapter.xhtml", progression: 0.42)
        let note = locator("chapter.xhtml", progression: 0.81)
        var history = ReadiumLinkHistory()
        history.recordJump(from: start)
        #expect(history.pop(.back) == start)
        history.recordDeparture(from: note, moving: .back)
        #expect(history.pop(.forward) == note)
        history.recordDeparture(from: start, moving: .forward)
        #expect(history.pop(.back) == start)
        history.recordDeparture(from: note, moving: .back)
        history.recordJump(from: start)
        #expect(history.pop(.forward) == nil)
    }

    @Test func evictsOnlyOldestEntries() {
        let old = locator("old.xhtml", progression: 0)
        let recent = locator("recent.xhtml", progression: 0.5)
        var history = ReadiumLinkHistory()
        history.recordJump(from: old)
        for _ in 0..<50 { history.recordJump(from: recent) }
        for _ in 0..<50 { #expect(history.pop(.back) == recent) }
        #expect(history.pop(.back) == nil)
    }

    @Test(arguments: [ReadiumJumpSource.link, .contents, .scrubber, .other])
    func routesOnlyEligibleJumps(source: ReadiumJumpSource) async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("chapter.xhtml", progression: 0.4)
        let other = locator("other.xhtml", progression: 0.1)
        let sameResource = locator("chapter.xhtml", progression: 0.8)
        #expect(await router.jump(from: start, to: sameResource, source: source) { true })
        #expect(router.canGoBack == (source == .link || source == .contents))
        router.reset()
        #expect(await router.jump(from: start, to: other, source: source) { true })
        #expect(router.canGoBack == (source != .other))
    }

    @Test func skipsMissingEntriesAndPreservesHistoryWhenNavigationFails() async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("chapter.xhtml", progression: 0.42)
        let missing = locator("missing.xhtml", progression: 0)
        let end = locator("end.xhtml", progression: 0.1)
        _ = await router.jump(from: start, to: missing, source: .link) { true }
        _ = await router.jump(from: missing, to: end, source: .link) { true }
        _ = await router.jump(from: end, to: start, source: .link) { false }

        await router.move(.back, from: end, resourceExists: { $0 != missing }) { target in
            #expect(target == start)
            return false
        }
        #expect(router.canGoBack)
        #expect(!router.canGoForward)
        await router.move(.back, from: end, resourceExists: { $0 != missing }) { target in
            #expect(target == start)
            return true
        }
        #expect(!router.canGoBack)
        #expect(router.canGoForward)
        router.reset()
        #expect(!router.canGoForward)
    }

    private func backTargets(
        _ router: ReadiumLinkHistoryRouter, from origin: ReadiumShared.Locator, count: Int
    ) async -> [ReadiumShared.Locator] {
        var targets: [ReadiumShared.Locator] = []
        var here = origin
        for _ in 0..<count {
            await router.move(.back, from: here, resourceExists: { _ in true }) { target in
                targets.append(target)
                here = target
                return true
            }
        }
        return targets
    }

    @Test func jumpRequestedDuringAnotherIsQueuedNotDropped() async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("a.xhtml", progression: 0.1)
        let note = locator("b.xhtml", progression: 0.2)
        let end = locator("c.xhtml", progression: 0.3)
        let gate = Gate()
        var navigated: [String] = []
        let first = Task {
            await router.jump(from: start, to: note, source: .link) {
                await gate.wait()
                navigated.append("first")
                return true
            }
        }
        while !router.isNavigating { await Task.yield() }
        let second = Task {
            await router.jump(from: note, to: end, source: .link) {
                navigated.append("second")
                return true
            }
        }
        for _ in 0..<10 { await Task.yield() }
        #expect(navigated.isEmpty)
        gate.open()
        #expect(await first.value)
        #expect(await second.value)
        #expect(navigated == ["first", "second"])
        #expect(await backTargets(router, from: end, count: 2) == [note, start])
    }

    @Test func resetDropsAJumpStillWaitingItsTurn() async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("a.xhtml", progression: 0.1)
        let note = locator("b.xhtml", progression: 0.2)
        let gate = Gate()
        var waitingRan = false
        let first = Task {
            await router.jump(from: start, to: note, source: .link) {
                await gate.wait()
                return true
            }
        }
        while !router.isNavigating { await Task.yield() }
        let waiting = Task {
            await router.jump(from: note, to: start, source: .link) {
                waitingRan = true
                return true
            }
        }
        for _ in 0..<10 { await Task.yield() }
        router.reset()  // The book closed or another opened.
        #expect(await waiting.value == false)
        #expect(!waitingRan)
        gate.open()
        _ = await first.value
    }

    @Test func resetAfterTheSlotIsHandedOnStillDropsTheWaiter() async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("a.xhtml", progression: 0.1)
        let note = locator("b.xhtml", progression: 0.2)
        let gate = Gate()
        var waitingRan = false
        let first = Task {
            let landed = await router.jump(from: start, to: note, source: .link) {
                await gate.wait()
                return true
            }
            // `end` has just handed the slot to the waiter, which has not
            // resumed yet: the book closes in this same turn.
            router.reset()
            return landed
        }
        while !router.isNavigating { await Task.yield() }
        let waiting = Task {
            await router.jump(from: note, to: start, source: .link) {
                waitingRan = true
                return true
            }
        }
        for _ in 0..<10 { await Task.yield() }
        gate.open()
        #expect(await first.value)
        #expect(await waiting.value == false)
        #expect(!waitingRan)
        #expect(!router.isNavigating)
        #expect(!router.canGoBack)
    }

    @Test func moveSkipsEntriesAtTheCurrentPlaceWithoutPushingThem() async {
        let router = ReadiumLinkHistoryRouter()
        let earlier = locator("a.xhtml", progression: 0.1)
        let here = locator("b.xhtml", progression: 0.5)
        _ = await router.jump(from: earlier, to: here, source: .link) { true }
        _ = await router.jump(from: here, to: earlier, source: .link) { true }
        // The second jump failed to leave `here` (or the reader came back to it):
        // its Back entry would be a no-op, so Back goes to `earlier`.
        var targets: [ReadiumShared.Locator] = []
        await router.move(.back, from: here, resourceExists: { _ in true }) { target in
            targets.append(target)
            return true
        }
        #expect(targets == [earlier])
        #expect(!router.canGoBack)
        var forward: [ReadiumShared.Locator] = []
        await router.move(.forward, from: earlier, resourceExists: { _ in true }) { target in
            forward.append(target)
            return true
        }
        #expect(forward == [here])
        #expect(!router.canGoForward)

        let lone = ReadiumLinkHistoryRouter()
        _ = await lone.jump(from: here, to: earlier, source: .link) { true }
        await lone.move(.back, from: here, resourceExists: { _ in true }) { _ in
            Issue.record("a no-op entry must not navigate")
            return true
        }
        #expect(!lone.canGoBack)
        #expect(!lone.canGoForward)
    }

    @Test func linkOriginIsCapturedBeforeTheTargetResolves() async {
        let start = locator("a.xhtml", progression: 0.1)
        let turned = locator("a.xhtml", progression: 0.2)
        let target = locator("notes.xhtml", progression: 0)
        let reader = FakeReader(current: start)
        let follow = ReadiumLinkFollow.start {
            reader.current
        } resolve: {
            reader.current = turned  // A page turn lands while the link resolves.
            return target
        } jump: { target, origin in
            reader.jumped = (target, origin)
            return true
        }
        #expect(await follow.value)
        #expect(reader.jumped?.target == target)
        #expect(reader.jumped?.origin == start)
    }

    @Test func linkOriginIsCapturedBeforeTheTaskRuns() async {
        let start = locator("a.xhtml", progression: 0.1)
        let target = locator("notes.xhtml", progression: 0)
        let reader = FakeReader(current: start)
        let follow = ReadiumLinkFollow.start {
            reader.current
        } resolve: {
            target
        } jump: { target, origin in
            reader.jumped = (target, origin)
            return true
        }
        // A page turn completes after the tap but before the task is scheduled.
        reader.current = locator("a.xhtml", progression: 0.2)
        #expect(await follow.value)
        #expect(reader.jumped?.origin == start)
    }

    @Test func unresolvedLinkDoesNotJump() async {
        let follow = ReadiumLinkFollow.start {
            locator("a.xhtml", progression: 0.1)
        } resolve: {
            nil
        } jump: { _, _ in
            Issue.record("must not jump")
            return true
        }
        #expect(await follow.value == false)
    }

    @Test func queuedOperationsRunInRequestOrderAndCannotBeOvertaken() async {
        let router = ReadiumLinkHistoryRouter()
        let gate = Gate()
        let log = FakeReader(current: nil)
        func place(_ index: Int) -> ReadiumShared.Locator {
            locator("c\(index).xhtml", progression: 0)
        }
        let first = Task {
            await router.jump(from: place(0), to: place(1), source: .link) {
                await gate.wait()
                log.order.append(1)
                // A new caller arriving as the first ends must queue behind
                // the callers already waiting.
                log.late = Task {
                    await router.jump(from: place(4), to: place(5), source: .link) {
                        log.order.append(4)
                        return true
                    }
                }
                return true
            }
        }
        while !router.isNavigating { await Task.yield() }
        var queued: [Task<Bool, Never>] = []
        for index in 2...3 {
            queued.append(Task {
                await router.jump(from: place(index), to: place(index + 1), source: .link) {
                    log.order.append(index)
                    return true
                }
            })
            for _ in 0..<5 { await Task.yield() }
        }
        #expect(log.order.isEmpty)
        gate.open()
        #expect(await first.value)
        for task in queued { #expect(await task.value) }
        #expect(await log.late?.value == true)
        #expect(log.order == [1, 2, 3, 4])
        #expect(!router.isNavigating)
    }
}

@MainActor
private final class FakeReader {
    var current: ReadiumShared.Locator?
    var jumped: (target: ReadiumShared.Locator, origin: ReadiumShared.Locator?)?
    var order: [Int] = []
    var late: Task<Bool, Never>?
    init(current: ReadiumShared.Locator?) { self.current = current }
}

@MainActor
private final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
