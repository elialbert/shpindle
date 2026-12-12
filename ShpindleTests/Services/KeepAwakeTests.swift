import Testing
import Foundation
@testable import Shpindle

@MainActor
struct KeepAwakeTests {
    final class Clock { var t = Date(timeIntervalSince1970: 1_000_000) }

    private func make(_ setting: KeepAwakeSetting) -> (KeepAwakeController, Clock, () -> Bool) {
        let clock = Clock()
        var disabled = false
        let ownership = KeepAwakeOwnership(apply: { disabled = $0 })
        let c = KeepAwakeController(setting: { setting }, now: { clock.t }, ownership: ownership)
        return (c, clock, { disabled })
    }

    @Test func defaultIsThirtyMinutes() {
        #expect(KeepAwakeSetting.default == .thirtyMinutes)
        let d = UserDefaults(suiteName: "keepawake-\(UUID())")!
        #expect(ReaderSettingsStore(defaults: d).keepScreenAwake == .thirtyMinutes)
    }

    @Test func settingPersists() {
        let d = UserDefaults(suiteName: "keepawake-\(UUID())")!
        ReaderSettingsStore(defaults: d).keepScreenAwake = .always
        #expect(ReaderSettingsStore(defaults: d).keepScreenAwake == .always)
        #expect(ReaderSettingsStore.allPersistedDefaultsKeys.contains(ReaderSettingsStore.keepScreenAwakeKey))
    }

    @Test func offNeverDisables() {
        let (c, _, disabled) = make(.off)
        c.readerAppeared(); c.interaction()
        #expect(!disabled())
    }

    @Test func alwaysDisablesWhileReading() {
        let (c, clock, disabled) = make(.always)
        c.readerAppeared()
        clock.t += 100_000; c.refresh()
        #expect(disabled())
    }

    @Test(arguments: [(KeepAwakeSetting.tenMinutes, 600.0), (.thirtyMinutes, 1800.0)])
    func windowExpiresAndInteractionRearms(setting: KeepAwakeSetting, window: Double) {
        let (c, clock, disabled) = make(setting)
        c.readerAppeared()
        #expect(disabled())
        clock.t += window - 1; c.refresh()
        #expect(disabled())
        clock.t += 2; c.refresh()
        #expect(!disabled())
        c.interaction()
        #expect(disabled())
    }

    @Test func speakingKeepsAwakePastWindow() {
        let (c, clock, disabled) = make(.tenMinutes)
        c.readerAppeared(); c.setSpeaking(true)
        clock.t += 3600; c.refresh()
        #expect(disabled())
        c.setSpeaking(false)
        #expect(disabled()) // window restarts when speech ends
        clock.t += 601; c.refresh()
        #expect(!disabled())
    }

    @Test func leavingReaderOrBackgroundingReenables() {
        let (c, _, disabled) = make(.always)
        c.readerAppeared()
        #expect(disabled())
        c.setAppActive(false)
        #expect(!disabled())
        c.setAppActive(true)
        #expect(disabled())
        c.readerDisappeared()
        #expect(!disabled())
    }

    @Test func notDisabledBeforeReaderAppears() {
        let (c, _, disabled) = make(.always)
        c.interaction()
        #expect(!disabled())
    }

    // MARK: - Ownership (task 0097)

    private final class Applied { var calls: [Bool] = [] }

    private func shared() -> (KeepAwakeOwnership, Applied) {
        let applied = Applied()
        return (KeepAwakeOwnership(apply: { applied.calls.append($0) }), applied)
    }

    @Test func overlappingReadersOnlyLastReleaseReenables() {
        let (own, applied) = shared()
        let clock = Clock()
        let a = KeepAwakeController(setting: { .always }, now: { clock.t }, ownership: own)
        let b = KeepAwakeController(setting: { .always }, now: { clock.t }, ownership: own)
        a.readerAppeared(); b.readerAppeared()
        #expect(applied.calls == [true]) // single disable for two owners
        a.readerDisappeared()
        #expect(applied.calls == [true]) // b still owns it
        #expect(own.ownerCount == 1)
        b.readerDisappeared()
        #expect(applied.calls == [true, false])
        #expect(own.ownerCount == 0)
    }

    @Test func doubleAppearAndDisappearAreIdempotent() {
        let (own, applied) = shared()
        let clock = Clock()
        let c = KeepAwakeController(setting: { .always }, now: { clock.t }, ownership: own)
        c.readerAppeared(); c.readerAppeared()
        #expect(applied.calls == [true])
        c.invalidate(); c.invalidate()
        #expect(applied.calls == [true, false])
        #expect(own.ownerCount == 0)
    }

    @Test func expiryTimerFiresAndReenables() async {
        let clock = Clock()
        let gate = SleepGate()
        var disabled = false
        let own = KeepAwakeOwnership(apply: { disabled = $0 })
        let c = KeepAwakeController(
            setting: { .tenMinutes }, now: { clock.t }, ownership: own,
            sleep: { try await gate.sleep($0) })
        c.readerAppeared()
        #expect(disabled)
        await gate.waitUntilSleeping()
        #expect(await gate.requested.last.map { $0 > 600 && $0 < 602 } == true)
        clock.t += 601
        await gate.fire()
        // How many hops the expiry takes is up to the scheduler: wait for it, bounded.
        for _ in 0..<200 where disabled { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(!disabled)
    }

    @Test func interactionCancelsStaleExpiryTimer() async {
        let clock = Clock()
        let gate = SleepGate()
        var disabled = false
        let own = KeepAwakeOwnership(apply: { disabled = $0 })
        let c = KeepAwakeController(
            setting: { .tenMinutes }, now: { clock.t }, ownership: own,
            sleep: { try await gate.sleep($0) })
        c.readerAppeared()
        await gate.waitUntilSleeping()
        clock.t += 300
        c.interaction() // restarts window; first timer is cancelled
        clock.t += 400  // 700s since appear, 400s since interaction
        await gate.waitUntilCancelled(1)
        #expect(await gate.cancelledCount == 1) // the first timer was cancelled
        await gate.fireAll()
        await Task.yield(); await Task.yield()
        #expect(disabled)
    }

    @Test func selectionAndHighlightNotificationsCountAsActivity() {
        let names = ReaderKeepAwakeModifier.selectionActivityNotifications
        #expect(names.contains(.readerSelectionPopoverRequested))
        #expect(names.contains(.readerHighlightTapped))
        #expect(names.contains(.readerTextSelected))
    }

    @Test func droppedControllerReleasesOwnership() async {
        let (own, applied) = shared()
        var c: KeepAwakeController? = KeepAwakeController(setting: { .always }, ownership: own)
        c?.readerAppeared()
        #expect(own.ownerCount == 1)
        c = nil
        for _ in 0..<200 where own.ownerCount > 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(own.ownerCount == 0)
        #expect(applied.calls == [true, false])
    }

    @Test func settingChangeTakesEffectImmediately() {
        let clock = Clock()
        var current = KeepAwakeSetting.off
        var disabled = false
        let own = KeepAwakeOwnership(apply: { disabled = $0 })
        let c = KeepAwakeController(setting: { current }, now: { clock.t }, ownership: own)
        c.readerAppeared()
        #expect(!disabled)
        current = .always
        c.refreshSetting()
        #expect(disabled)
        current = .off
        c.refreshSetting()
        #expect(!disabled)
    }
}

/// Test scheduler: sleeps park until `fire()`; cancellation throws.
actor SleepGate {
    private(set) var requested: [TimeInterval] = []
    private var waiters: [(id: Int, cont: CheckedContinuation<Void, Error>)] = []
    private var next = 0
    private(set) var cancelledCount = 0

    func sleep(_ seconds: TimeInterval) async throws {
        requested.append(seconds)
        let id = next; next += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                waiters.append((id, cont))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        if let i = waiters.firstIndex(where: { $0.id == id }) {
            cancelledCount += 1
            waiters.remove(at: i).cont.resume(throwing: CancellationError())
        }
    }

    func waitUntilSleeping() async {
        while waiters.isEmpty { await Task.yield() }
    }
    func waitUntilCancelled(_ n: Int) async {
        while cancelledCount < n { await Task.yield() }
    }
    func fire() { if !waiters.isEmpty { waiters.removeLast().cont.resume() } }
    func fireAll() { for w in waiters { w.cont.resume() }; waiters = [] }
}
