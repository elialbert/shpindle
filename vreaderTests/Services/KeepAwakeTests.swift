import Testing
import Foundation
@testable import vreader

@MainActor
struct KeepAwakeTests {
    final class Clock { var t = Date(timeIntervalSince1970: 1_000_000) }

    private func make(_ setting: KeepAwakeSetting) -> (KeepAwakeController, Clock, () -> Bool) {
        let clock = Clock()
        var disabled = false
        let c = KeepAwakeController(setting: { setting }, now: { clock.t }, apply: { disabled = $0 })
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
}
