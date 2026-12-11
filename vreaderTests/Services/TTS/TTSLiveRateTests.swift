// Purpose: Task 0155 — a speed change while reading aloud restarts from the next
// word at the new speed (once, after the slider settles).

import Testing
import Foundation
import AVFoundation
@testable import vreader

@Suite("TTS live speed change (0155)")
@MainActor
struct TTSLiveRateTests {
    private let text = "One two three four five six seven eight nine ten."
    private let settle: Duration = .milliseconds(40)

    private func make() -> (TTSService, MockSpeechSynthesizer) {
        let mock = MockSpeechSynthesizer()
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            rateApplyDelay: settle, synthesizerFactory: { mock })
        return (service, mock)
    }

    /// Lets the debounce elapse (and then some) when nothing is expected to happen.
    private func waitPastDebounce() async { try? await Task.sleep(for: settle * 4) }

    @Test func speaking_restartsFromNextWordAtNewRate() async {
        let (service, mock) = make()
        service.rate = 0.5
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 4, length: 3, fromOffset: 0) // "two"
        service.rate = TTSService.maxRate
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].speechString == "three four five six seven eight nine ten.")
        #expect(mock.spokenUtterances[1].rate == TTSService.utteranceRate(forSpeed: TTSService.maxRate))
        #expect(service.currentOffsetUTF16 == 8)
        #expect(service.state == .speaking)
    }

    @Test func restartKeepsTheSession() async {
        let (service, mock) = make()
        service.startReading(text: text, fromOffset: 0)
        let revision = service.readingStartRevision
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 1.0
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(service.readingStartRevision == revision)
    }

    @Test func ratesDifferAcross1_25x_2x_3x() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        var rates: [Float] = []
        for setting in [Float(0.5), Float(1.0), TTSService.maxRate] {
            let before = mock.spokenUtterances.count
            service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
            service.rate = setting
            await pollUntil { mock.spokenUtterances.count > before }
            rates.append(mock.spokenUtterances.last?.rate ?? -1)
        }
        // First change 0.5 -> 0.5 is the unchanged default, so it speaks no new utterance.
        #expect(rates.count == 3)
        #expect(Set(rates).count >= 2)
        #expect(mock.spokenUtterances.last?.rate == 1.0)
    }

    @Test func slowAndFastDistinctRates() {
        let r = [Float(0.5), 1.0, TTSService.maxRate].map { TTSService.utteranceRate(forSpeed: $0) }
        #expect(Set(r).count == 3)
    }

    @Test func paused_doesNotRestart_resumeSpeaksFromNextWordAtNewRate() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.pause()
        service.rate = TTSService.maxRate
        await waitPastDebounce()
        #expect(service.state == .paused)
        #expect(mock.spokenUtterances.count == 1)
        service.resume()
        #expect(service.state == .speaking)
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].speechString.hasPrefix("two"))
        #expect(mock.spokenUtterances[1].rate == 1.0)
    }

    @Test func repeatedPausedChanges_dontSkipWords() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.pause()
        service.rate = 1.0
        await waitPastDebounce()
        service.rate = TTSService.maxRate
        await waitPastDebounce()
        #expect(service.currentOffsetUTF16 == 0)
        service.resume()
        #expect(mock.spokenUtterances.last?.speechString.hasPrefix("two") == true)
    }

    @Test func pausedOnLastWord_resumeRestartsAtNewRateFromThatWord() async {
        let (service, mock) = make()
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
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.pause()
        service.resume()
        #expect(mock.spokenUtterances.count == 1)
        #expect(mock.resumeCalled)
    }

    @Test func interruptionAfterChange_stillAutoResumesAtNewRate() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = TTSService.maxRate
        service.handleSessionEvent(.interruptionBegan)   // before the debounce fires
        await waitPastDebounce()
        #expect(service.state == .paused)
        service.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(service.state == .speaking)
        #expect(mock.spokenUtterances.last?.rate == 1.0)
    }

    @Test func longGapAfterWord_stillFindsNextWord() async {
        let (service, mock) = make()
        let t = "One" + String(repeating: " ", count: 1500) + "two three"
        service.startSpeaking(text: t, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 1.2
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
        let reader = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                rateApplyDelay: settle, synthesizerFactory: { mock })
        let settings = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                  synthesizerFactory: { MockSpeechSynthesizer() })
        reader.startSpeaking(text: text, fromOffset: 0)
        reader.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        settings.rate = TTSService.maxRate
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.last?.rate == 1.0)
        #expect(reader.state == .speaking)
    }

    @Test func idle_onlySavesTheValue() async {
        let (service, mock) = make()
        service.rate = 1.2
        await waitPastDebounce()
        #expect(mock.spokenUtterances.isEmpty)
        #expect(service.rate == 1.2)
        #expect(service.state == .idle)
    }

    @Test func unchangedValue_doesNotRestart() async {
        let (service, mock) = make()
        service.rate = 0.9
        service.startSpeaking(text: text, fromOffset: 0)
        service.rate = 0.9
        await waitPastDebounce()
        #expect(mock.spokenUtterances.count == 1)
    }

    @Test func draggedAwayAndBack_doesNotRestart() async {
        let (service, mock) = make()
        service.rate = 0.9
        service.startSpeaking(text: text, fromOffset: 0)
        service.rate = 1.2
        service.rate = 0.9
        await waitPastDebounce()
        #expect(mock.spokenUtterances.count == 1)
    }

    @Test func manyQuickChanges_makeOneRestart() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        for step in 1...10 { service.rate = 0.5 + Float(step) * 0.1 }
        await pollUntil { mock.spokenUtterances.count >= 2 }
        await waitPastDebounce()
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].rate == TTSService.utteranceRate(forSpeed: service.rate))
    }

    @Test func lastWord_letsItFinish() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 45, length: 4, fromOffset: 0) // "ten"
        service.rate = 1.2
        await waitPastDebounce()
        #expect(mock.spokenUtterances.count == 1)
        #expect(service.state == .speaking)
    }

    @Test func punctuationAfterWord_isSkipped() async {
        let (service, mock) = make()
        let t = "Hello, world! Fine."
        service.startSpeaking(text: t, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 5, fromOffset: 0)
        service.rate = 1.2
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.last?.speechString == "world! Fine.")
    }

    @Test func cjkWithoutSpaces_movesToNextWord() async {
        let (service, mock) = make()
        let t = "我喜欢读书，也喜欢听书。今天天气很好。"
        service.startSpeaking(text: t, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 1, fromOffset: 0)
        service.rate = 1.2
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(mock.spokenUtterances.count == 2)
        let spoken = mock.spokenUtterances[1].speechString
        #expect(spoken.count < t.count && t.hasSuffix(spoken))
        #expect(service.currentOffsetUTF16 > 0)
    }

    @Test func nextChunkUsesNewRate() async {
        let (service, mock) = make()
        let long = String(repeating: "word ", count: 1500) // > one chunk
        service.startSpeaking(text: long, fromOffset: 0)
        service.rate = TTSService.maxRate
        service.simulateWillSpeakRange(location: 0, length: 4, fromOffset: 0)
        await pollUntil { mock.spokenUtterances.count >= 2 }
        let current = mock.spokenUtterances.last!
        service.speechSynthesizer(AVSpeechSynthesizer(), didFinish: current)
        await pollUntil { mock.spokenUtterances.count >= 3 }
        #expect(mock.spokenUtterances.last?.rate == 1.0)
    }

    @Test func stopCancelsPendingRestart() async {
        let (service, mock) = make()
        service.startSpeaking(text: text, fromOffset: 0)
        service.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        service.rate = 1.2
        service.stop()
        await waitPastDebounce()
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

    private func readerAndSettings(delay: Duration) -> (TTSService, TTSService, MockSpeechSynthesizer) {
        let prefs = TTSPreferences.ephemeral()
        let mock = MockSpeechSynthesizer()
        let reader = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                rateApplyDelay: delay, synthesizerFactory: { mock })
        let settings = TTSService(preferences: prefs, previewSynthesizerFactory: { MockSpeechSynthesizer() },
                                  synthesizerFactory: { MockSpeechSynthesizer() })
        reader.startSpeaking(text: text, fromOffset: 0)
        reader.simulateWillSpeakRange(location: 0, length: 3, fromOffset: 0)
        return (reader, settings, mock)
    }

    @Test func settingsDrag_restartsOnceAfterTheLastChange() async {
        let (reader, settings, mock) = readerAndSettings(delay: .milliseconds(300))
        defer { withExtendedLifetime(reader) {} }
        settings.rate = 1.0
        try? await Task.sleep(for: .milliseconds(200))
        settings.rate = TTSService.maxRate
        let lastChange = ContinuousClock.now
        await pollUntil { mock.spokenUtterances.count >= 2 }
        let waited = ContinuousClock.now - lastChange
        #expect(waited >= .milliseconds(250))   // the first change's debounce was reset
        try? await Task.sleep(for: .milliseconds(500))
        #expect(mock.spokenUtterances.count == 2)
        #expect(mock.spokenUtterances[1].rate == 1.0)
    }

    @Test func unrelatedDefaultsWrite_doesNotDelayTheRestart() async {
        let (reader, settings, mock) = readerAndSettings(delay: .milliseconds(300))
        defer { withExtendedLifetime(reader) {} }
        settings.rate = TTSService.maxRate
        let changed = ContinuousClock.now
        try? await Task.sleep(for: .milliseconds(200))
        UserDefaults.standard.set(UUID().uuidString, forKey: "tts-0155-unrelated")
        await pollUntil { mock.spokenUtterances.count >= 2 }
        #expect(ContinuousClock.now - changed < .milliseconds(450))
        #expect(mock.spokenUtterances.count == 2)
    }

    @Test func nextWordStart_longCurrentWord_isNotSplitAtTheWindow() {
        let t = String(repeating: "x", count: 650) + " next"
        #expect(TTSService.nextWordStart(in: t, after: 0) == 651)
    }
}
