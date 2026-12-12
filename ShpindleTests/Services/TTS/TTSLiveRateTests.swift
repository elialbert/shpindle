// Purpose: Task 0155 — a speed change while reading aloud restarts from the next
// word at the new speed (once, after the slider settles).

import Testing
import Foundation
import AVFoundation
@testable import Shpindle

@Suite("TTS live speed change (0155)")
@MainActor
struct TTSLiveRateTests {
    private let text = "One two three four five six seven eight nine ten."
    private let settle: Duration = .milliseconds(40)

    private func make() -> (TTSService, MockSpeechSynthesizer, ManualSleeper) {
        let mock = MockSpeechSynthesizer()
        let clock = ManualSleeper()
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            rateApplyDelay: settle, rateApplySleep: clock.sleep, synthesizerFactory: { mock })
        return (service, mock, clock)
    }

    /// Finishes the debounce once `requests` speed changes have armed it (task 0167:
    /// no wall-clock wait). Stale, cancelled sleeps are fired too; they do nothing.
    /// Then awaits the debounce task itself, so the caller asserts after the restart ran (or not).
    private func elapse(
        _ service: TTSService, _ clock: ManualSleeper, requests: Int = 1,
        task armedTask: Task<Void, Never>? = nil
    ) async {
        await clock.waitUntilRequested(count: requests)
        let task = armedTask ?? service.rateApplyTaskForTests
        await clock.fireAll()
        await task?.value   // the restart (or the decision not to) has run
    }

    @Test func speaking_restartsFromNextWordAtNewRate() async {
        let (service, mock, clock) = make()
        service.rate = 0.5
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 4, length: 3, fromOffset: 0) // "two"
        service.rate = TTSService.maxRate
        await elapse(service, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].speechString == "three four five six seven eight nine ten.")
        #expect(mock.spokenUtterances[1].rate == TTSService.utteranceRate(forSpeed: TTSService.maxRate))
        #expect(service.currentOffsetUTF16 == 8)
        #expect(service.state == .speaking)
    }

    @Test func restartKeepsTheSession() async {
        let (service, mock, clock) = make()
        service.startReading(text: text, fromOffset: 0)
        let revision = service.readingStartRevision
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 1.0
        await elapse(service, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(service.readingStartRevision == revision)
    }

    @Test func ratesDifferAcross1_25x_2x_3x() async {
        // A fresh service per setting, so one restart can't affect the next.
        var rates: [Float] = []
        for setting in [Float(1.0), TTSService.maxRate] {
            let (service, mock, clock) = make()
            service.startSpeaking(text: text, fromOffset: 0)
            service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
            service.rate = setting
            await elapse(service, clock)
            await pollUntil { mock.spokenUtterances.count >= 2 }
            rates.append(mock.spokenUtterances.last?.rate ?? -1)
        }
        // The unchanged default (0.5) speaks no new utterance.
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 0.5
        await elapse(service, clock)
        #expect(mock.spokenUtterances.count == 1)
        #expect(rates.count == 2)
        #expect(Set(rates).count == 2)
        #expect(rates.last == 1.0)
    }

    @Test func slowAndFastDistinctRates() {
        let r = [Float(0.5), 1.0, TTSService.maxRate].map { TTSService.utteranceRate(forSpeed: $0) }
        #expect(Set(r).count == 3)
    }

    @Test func paused_doesNotRestart_resumeSpeaksFromNextWordAtNewRate() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.pause()
        service.rate = TTSService.maxRate   // paused: nothing is armed
        #expect(service.rateApplyTaskForTests == nil)
        #expect(await clock.requested.isEmpty, "a paused change must not arm a debounce")
        #expect(service.state == .paused)
        #expect(mock.spokenUtterances.count == 1)
        service.resume()
        #expect(service.state == .speaking)
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].speechString.hasPrefix("two"))
        #expect(mock.spokenUtterances[1].rate == 1.0)
    }

    @Test func repeatedPausedChanges_dontSkipWords() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.pause()
        service.rate = 1.0   // paused: nothing is armed
        service.rate = TTSService.maxRate
        #expect(service.rateApplyTaskForTests == nil)
        #expect(await clock.requested.isEmpty, "paused changes must not arm a debounce")
        #expect(service.currentOffsetUTF16 == 0)
        service.resume()
        #expect(mock.spokenUtterances.last?.speechString.hasPrefix("two") == true)
    }

    @Test func pausedOnLastWord_resumeRestartsAtNewRateFromThatWord() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 45, length: 4, fromOffset: 0)
        service.pause()
        service.rate = TTSService.maxRate
        service.resume()
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].speechString == "ten.")
        #expect(mock.spokenUtterances[1].rate == 1.0)
        #expect(service.state == .speaking)
    }

    @Test func pausedWithoutSpeedChange_resumeContinuesSameUtterance() {
        let (service, mock, _) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.pause()
        service.resume()
        #expect(mock.spokenUtterances.count == 1)
        #expect(mock.resumeCalled)
    }

    @Test func interruptionAfterChange_stillAutoResumesAtNewRate() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = TTSService.maxRate
        let pendingRestart = service.rateApplyTaskForTests
        service.handleSessionEvent(.interruptionBegan)   // before the debounce fires
        await elapse(service, clock, task: pendingRestart)
        #expect(service.state == .paused)
        service.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(service.state == .speaking)
        #expect(mock.spokenUtterances.last?.rate == 1.0)
    }

    @Test func longGapAfterWord_stillFindsNextWord() async {
        let (service, mock, clock) = make()
        let t = "One" + String(repeating: " ", count: 1500) + "two three"
        service.startSpeaking(text: t, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 1.2
        await elapse(service, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.last?.speechString == "two three")
    }

    @Test func nextWordStart_basics() {
        #expect(TTSService.nextWordStart(in: "a b", after: 0) == 2)
        #expect(TTSService.nextWordStart(in: "a   ", after: 0) == nil)
        #expect(TTSService.nextWordStart(in: "a", after: 5) == nil)
    }

    @Test func changeFromAnotherService_reachesTheReadingOne() async {
        // Settings has its own service over the same saved prefs.
        let prefs = TTSPreferences.ephemeral()
        let mock = MockSpeechSynthesizer()
        let clock = ManualSleeper()
        let reader = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                rateApplyDelay: settle, rateApplySleep: clock.sleep, synthesizerFactory: { mock })
        let settings = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                  synthesizerFactory: { MockSpeechSynthesizer() })
        reader.startSpeaking(text: text, fromOffset: 0)
        reader.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        settings.rate = TTSService.maxRate
        await clock.waitUntilRequested(count: 1)
        await elapse(reader, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.last?.rate == 1.0)
        #expect(reader.state == .speaking)
    }

    @Test func idle_onlySavesTheValue() async {
        let (service, mock, clock) = make()
        service.rate = 1.2   // idle: nothing is armed
        #expect(service.rateApplyTaskForTests == nil)
        #expect(await clock.requested.isEmpty, "an idle change must not arm a debounce")
        #expect(mock.spokenUtterances.isEmpty)
        #expect(service.rate == 1.2)
        #expect(service.state == .idle)
    }

    @Test func unchangedValue_doesNotRestart() async {
        let (service, mock, clock) = make()
        service.rate = 0.9
        service.startSpeaking(text: text, fromOffset: 0)
        service.rate = 0.9
        await elapse(service, clock)
        #expect(mock.spokenUtterances.count == 1)
    }

    @Test func draggedAwayAndBack_doesNotRestart() async {
        let (service, mock, clock) = make()
        service.rate = 0.9
        service.startSpeaking(text: text, fromOffset: 0)
        service.rate = 1.2
        service.rate = 0.9
        await elapse(service, clock, requests: 2)
        #expect(mock.spokenUtterances.count == 1)
    }

    @Test func manyQuickChanges_makeOneRestart() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        for step in 1...10 { service.rate = 0.5 + Float(step) * 0.1 }
        await elapse(service, clock, requests: 10)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].rate == TTSService.utteranceRate(forSpeed: service.rate))
    }

    @Test func lastWord_letsItFinish() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 45, length: 4, fromOffset: 0) // "ten"
        service.rate = 1.2
        await elapse(service, clock)
        #expect(mock.spokenUtterances.count == 1)
        #expect(service.state == .speaking)
    }

    @Test func punctuationAfterWord_isSkipped() async {
        let (service, mock, clock) = make()
        let t = "Hello, world! Fine."
        service.startSpeaking(text: t, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 5, fromOffset: 0)
        service.rate = 1.2
        await elapse(service, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.last?.speechString == "world! Fine.")
    }

    @Test func cjkWithoutSpaces_movesToNextWord() async {
        let (service, mock, clock) = make()
        let t = "我喜欢读书，也喜欢听书。今天天气很好。"
        service.startSpeaking(text: t, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 1, fromOffset: 0)
        service.rate = 1.2
        await elapse(service, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.count == 2)
        let spoken = mock.spokenUtterances[1].speechString
        #expect(spoken.count < t.count && t.hasSuffix(spoken))
        #expect(service.currentOffsetUTF16 > 0)
    }

    @Test func nextChunkUsesNewRate() async {
        let (service, mock, clock) = make()
        let long = String(repeating: "word ", count: 1500) // > one chunk
        service.startSpeaking(text: long, fromOffset: 0)
        service.rate = TTSService.maxRate
        service.simulateWillSpeakRange(location: 0, length: 4, fromOffset: 0)
        await elapse(service, clock)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        let current = mock.spokenUtterances.last!
        service.speechSynthesizer(AVSpeechSynthesizer(), didFinish: current)
        await pollUntil { mock.spokenUtterances.count >= 3 }
        #expect(mock.spokenUtterances.last?.rate == 1.0)
    }

    @Test func stopCancelsPendingRestart() async {
        let (service, mock, clock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 1.2
        await clock.waitUntilRequested(count: 1)
        let pendingRestart = service.rateApplyTaskForTests
        service.stop()
        // Bounded waits, asserted before anything is awaited: if stop() stops cancelling
        // the restart, this fails instead of hanging on a task parked in the manual clock.
        await pollUntil(timeout: .seconds(5)) { pendingRestart?.isCancelled == true }
        #expect(pendingRestart?.isCancelled == true)
        await pollUntil(timeout: .seconds(5)) { await clock.cancelledCount >= 1 }
        #expect(await clock.cancelledCount >= 1)
        await clock.fireAll()
        await pendingRestart?.value   // the cancelled restart has finished
        #expect(mock.spokenUtterances.count == 1)
        #expect(service.state == .idle)
    }

    @Test func syncedRateWrittenAfterLocalChange_isNotRevertedByTheService() {
        // The service reads the saved value, so a local change is what sync sees.
        let prefs = TTSPreferences.ephemeral()
        let service = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() }, synthesizerFactory: { MockSpeechSynthesizer() })
        service.rate = 1.3
        #expect(prefs.rate == 1.3)
        #expect(service.rate == 1.3)
    }

    private func readerAndSettings(delay: Duration) -> (TTSService, TTSService, MockSpeechSynthesizer, ManualSleeper) {
        let prefs = TTSPreferences.ephemeral()
        let mock = MockSpeechSynthesizer()
        let clock = ManualSleeper()
        let reader = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                rateApplyDelay: delay, rateApplySleep: clock.sleep, synthesizerFactory: { mock })
        let settings = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                  synthesizerFactory: { MockSpeechSynthesizer() })
        reader.startSpeaking(text: text, fromOffset: 0)
        reader.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        return (reader, settings, mock, clock)
    }

    @Test func settingsDrag_restartsOnceAfterTheLastChange() async {
        let (reader, settings, mock, clock) = readerAndSettings(delay: .milliseconds(300))
        defer { withExtendedLifetime(reader) {} }
        settings.rate = 1.0
        await clock.waitUntilRequested(count: 1)
        settings.rate = TTSService.maxRate
        await clock.waitUntilRequested(count: 2)
        // The debounce has not elapsed, so nothing restarted; the first change's
        // wait was cancelled and the interval is the production one.
        #expect(mock.spokenUtterances.count == 1)
        await pollUntil { await clock.cancelledCount >= 1 }
        #expect(await clock.cancelledCount >= 1, "the first change's wait was not reset")
        #expect(await clock.requested == [.milliseconds(300), .milliseconds(300)])
        await elapse(reader, clock, requests: 2)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].rate == 1.0)
    }

    @Test func unrelatedDefaultsWrite_doesNotDelayTheRestart() async {
        let (reader, settings, mock, clock) = readerAndSettings(delay: .milliseconds(300))
        defer { withExtendedLifetime(reader) {} }
        settings.rate = TTSService.maxRate
        await clock.waitUntilSleeping()
        UserDefaults.standard.set(UUID().uuidString, forKey: "tts-0155-unrelated")
        await Task.yield()
        // The unrelated write must not have re-armed (cancelled) the pending restart.
        #expect(await clock.cancelledCount == 0)
        await clock.fireAll()
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(await clock.requested.count == 1)
        #expect(mock.spokenUtterances.count == 2)
    }

    @Test func nextWordStart_longCurrentWord_isNotSplitAtTheWindow() {
        let t = String(repeating: "x", count: 650) + " next"
        #expect(TTSService.nextWordStart(in: t, after: 0) == 651)
    }
}
