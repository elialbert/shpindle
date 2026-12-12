// Purpose: Tests for Read-aloud voice choice (task 0115): ranking, fallback,
// utterance voice, mid-read switch, hint, persistence, preview.

import Testing
import Foundation
import AVFoundation
@testable import Shpindle

private let enPremium = TTSVoice(id: "en.prem", name: "Zoe", language: "en-US", quality: .premium)
private let enEnhanced = TTSVoice(id: "en.enh", name: "Evan", language: "en-US", quality: .enhanced)
private let enDefault = TTSVoice(id: "en.def", name: "Samantha", language: "en-US", quality: .default)
private let frPremium = TTSVoice(id: "fr.prem", name: "Amélie", language: "fr-FR", quality: .premium)
private let frDefault = TTSVoice(id: "fr.def", name: "Thomas", language: "fr-FR")
private let novelty = TTSVoice(id: "nov", name: "Bubbles", language: "en-US", quality: .premium, isNovelty: true)

private struct StubVoices: TTSVoiceProviding {
    var voices: [TTSVoice]
    func installedVoices() -> [TTSVoice] { voices }
}

private let english = "The quick brown fox jumps over the lazy dog and keeps running through the quiet field."

private final class Counter { var n = 0 }

@MainActor
private func makeService(
    _ voices: [TTSVoice], prefs: TTSPreferences = .ephemeral(), deactivations: Counter = Counter()
) -> (TTSService, MockSpeechSynthesizer) {
    let mock = MockSpeechSynthesizer()
    let service = TTSService(
        preferences: prefs, voiceProvider: StubVoices(voices: voices),
        previewSynthesizerFactory: { MockSpeechSynthesizer() },
        sessionDeactivator: { deactivations.n += 1 }, synthesizerFactory: { mock })
    return (service, mock)
}

@Suite("TTS voice ranking")
struct TTSVoiceRankingTests {
    @Test func premiumBeatsEnhancedBeatsDefault() {
        let best = TTSVoiceCatalog.best(forLanguage: "en", in: [enDefault, enEnhanced, enPremium])
        #expect(best == enPremium)
        #expect(TTSVoiceCatalog.best(forLanguage: "en", in: [enDefault, enEnhanced]) == enEnhanced)
    }

    @Test func bookLanguageWinsOverHigherQualityElsewhere() {
        let best = TTSVoiceCatalog.best(forLanguage: "en-GB", in: [frPremium, enDefault])
        #expect(best == enDefault)
        let split = TTSVoiceCatalog.split([frPremium, enDefault], language: "en")
        #expect(split.matching == [enDefault])
        #expect(split.others == [frPremium])
    }

    @Test func noveltyVoicesAreNeverOffered() {
        #expect(TTSVoiceCatalog.best(forLanguage: "en", in: [novelty, enDefault]) == enDefault)
        #expect(TTSVoiceCatalog.split([novelty, enDefault], language: "en").matching == [enDefault])
    }

    @Test func groupsAreOrderedPremiumEnhancedDefault() {
        let groups = TTSVoiceCatalog.grouped([enDefault, enPremium, enEnhanced])
        #expect(groups.map(\.quality) == [.premium, .enhanced, .default])
    }

    @Test func detailShowsQualityAndRegion() {
        #expect(enPremium.detail.hasPrefix("Premium · "))
    }
}

@Suite("TTS voice hint")
struct TTSVoiceHintTests {
    @Test func showsWhenOnlyDefaultInstalled() {
        #expect(TTSVoiceCatalog.showsDownloadHint(forLanguage: "en", in: [enDefault, frPremium]))
        #expect(TTSVoiceCatalog.showsDownloadHint(forLanguage: "en", in: []))
    }

    @Test func hiddenWhenEnhancedOrPremiumInstalled() {
        #expect(!TTSVoiceCatalog.showsDownloadHint(forLanguage: "en", in: [enDefault, enEnhanced]))
        #expect(!TTSVoiceCatalog.showsDownloadHint(forLanguage: "en", in: [enPremium]))
    }

    @Test func noveltyDoesNotCountAsBetter() {
        #expect(TTSVoiceCatalog.showsDownloadHint(forLanguage: "en", in: [enDefault, novelty]))
    }
}

@Suite("TTSService voices")
struct TTSServiceVoiceTests {
    @Test @MainActor func defaultsToBestInstalledVoiceForBookLanguage() {
        let (service, mock) = makeService([enDefault, enPremium, frPremium])
        service.startSpeaking(text: english)
        #expect(mock.lastUtteranceVoiceID == "en.prem")
        #expect(service.activeLanguage == "en")
    }

    @Test @MainActor func savedVoiceIsSetOnEveryUtterance() {
        let (service, mock) = makeService([enDefault, enPremium, enEnhanced])
        service.selectVoice(enEnhanced, forLanguage: "en")
        service.startSpeaking(text: english)
        service.startSpeaking(text: english, fromOffset: 10)
        #expect(mock.spoken.map(\.voiceID) == ["en.enh", "en.enh"])
    }

    @Test @MainActor func missingSavedVoiceFallsBackToBest() {
        let prefs = TTSPreferences.ephemeral()
        prefs.setVoiceID("gone.voice", forLanguage: "en")
        let (service, mock) = makeService([enDefault, enEnhanced], prefs: prefs)
        service.startSpeaking(text: english)
        #expect(mock.lastUtteranceVoiceID == "en.enh")
        #expect(service.effectiveVoice(forLanguage: "en") == enEnhanced)
    }

    @Test @MainActor func switchingVoiceMidReadRestartsAtCurrentOffset() {
        let (service, mock) = makeService([enDefault, enPremium])
        service.startSpeaking(text: english)
        service.simulateWillSpeakRange(location: 16, length: 3, fromOffset: 0)
        service.selectVoice(enDefault, forLanguage: "en")
        #expect(mock.spoken.count == 2)
        #expect(mock.spoken[1].voiceID == "en.def")
        #expect(mock.spoken[1].text == String(english.dropFirst(16)))
        #expect(service.currentOffsetUTF16 == 16)
        #expect(service.state == .speaking)
    }

    @Test @MainActor func switchingVoiceWhileIdleDoesNotSpeak() {
        let (service, mock) = makeService([enDefault, enPremium])
        service.selectVoice(enDefault, forLanguage: "en")
        #expect(!mock.speakCalled)
    }

    @Test @MainActor func switchingVoiceInOtherLanguageDoesNotRestart() {
        let (service, mock) = makeService([enDefault, frPremium])
        service.startSpeaking(text: english)
        service.selectVoice(frPremium, forLanguage: "fr")
        #expect(mock.spoken.count == 1)
    }

    @Test @MainActor func rateAndVoicePersistAcrossServices() {
        let prefs = TTSPreferences.ephemeral()
        let (a, _) = makeService([enDefault, enPremium], prefs: prefs)
        a.rate = 0.8
        a.selectVoice(enDefault, forLanguage: "en")
        let (b, mock) = makeService([enDefault, enPremium], prefs: prefs)
        #expect(b.rate == 0.8)
        b.startSpeaking(text: english)
        #expect(mock.lastUtteranceVoiceID == "en.def")
    }

    @Test @MainActor func previewStopsReadAloudAndLeavesPositionAlone() {
        let (service, mock) = makeService([enDefault, enPremium])
        service.startSpeaking(text: english)
        service.simulateWillSpeakRange(location: 5, length: 3, fromOffset: 0)
        service.preview(enPremium)
        #expect(mock.stopCalled)
        #expect(service.state == .idle)
        #expect(service.previewingVoiceID == "en.prem")
        service.stopPreview()
        #expect(service.previewingVoiceID == nil)
    }

    @Test @MainActor func previewDoesNotDismissVoicePicker() {
        let (service, _) = makeService([enDefault, enPremium])
        service.startSpeaking(text: english)
        service.isVoicePickerPresented = true
        service.preview(enPremium)
        #expect(service.state == .idle)
        #expect(service.isVoicePickerPresented, "picker lives on the service, not the bar that preview removes")
        #expect(service.previewingVoiceID == "en.prem")
    }

    @Test @MainActor func stoppingPreviewReleasesAudioSession() {
        let count = Counter()
        let (service, _) = makeService([enDefault, enPremium], deactivations: count)
        service.preview(enPremium)
        #expect(count.n == 0)
        service.stopPreview()
        #expect(count.n == 1)
    }

    @Test @MainActor func switchingPreviewKeepsSessionUntilStopped() {
        let count = Counter()
        let (service, _) = makeService([enDefault, enPremium], deactivations: count)
        service.preview(enDefault)
        service.preview(enPremium)
        #expect(count.n == 0)
        service.preview(enPremium)  // toggle off
        #expect(count.n == 1)
    }

    @Test @MainActor func stoppingPreviewKeepsSessionWhileReadAloudActive() {
        let count = Counter()
        let (service, _) = makeService([enDefault, enPremium], deactivations: count)
        service.startSpeaking(text: english)
        service.stopPreview()  // e.g. picker dismissed mid-read
        #expect(count.n == 0)
    }

    @Test @MainActor func previewCompletionReleasesAudioSession() async {
        let count = Counter()
        let mock = MockSpeechSynthesizer()
        let previewMock = MockSpeechSynthesizer()
        let service = TTSService(
            preferences: .ephemeral(), voiceProvider: StubVoices(voices: [enPremium]),
            previewSynthesizerFactory: { previewMock },
            sessionDeactivator: { count.n += 1 }, synthesizerFactory: { mock })
        service.preview(enPremium)
        let delegate = previewMock.delegateTarget
        delegate?.speechSynthesizer?(AVSpeechSynthesizer(), didFinish: AVSpeechUtterance(string: "x"))
        for _ in 0..<50 where service.previewingVoiceID != nil { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(service.previewingVoiceID == nil)
        #expect(count.n == 1)
    }
}
