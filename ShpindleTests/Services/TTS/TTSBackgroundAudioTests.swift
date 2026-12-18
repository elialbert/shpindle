import Testing
import Foundation
import AVFoundation
import MediaPlayer
import CoreGraphics
@testable import Shpindle

private final class FakeSession: AudioSessionControlling {
    var category: AVAudioSession.Category?
    var mode: AVAudioSession.Mode?
    var options: AVAudioSession.CategoryOptions?
    var activeCalls: [Bool] = []
    func setCategory(_ c: AVAudioSession.Category, mode m: AVAudioSession.Mode,
                     options o: AVAudioSession.CategoryOptions) throws { category = c; mode = m; options = o }
    func setActive(_ a: Bool, options: AVAudioSession.SetActiveOptions) throws { activeCalls.append(a) }
}

private final class FakeSink: NowPlayingSink { var info: [String: Any]? }

@MainActor
private final class FakeRegistrar: RemoteCommandRegistering {
    var handlers: TTSRemoteHandlers?
    func register(_ h: TTSRemoteHandlers) { handlers = h }
    func unregister() { handlers = nil }
}

private let sampleText = "First sentence here. Second sentence follows. Third one ends it."

@MainActor
private func makeService(session: AudioSessionControlling = FakeSession()) -> TTSService {
    TTSService(preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
               audioSession: session, synthesizerFactory: { MockSpeechSynthesizer() })
}

@MainActor
private func makeRemote(_ service: TTSService, sink: FakeSink = FakeSink(),
                        registrar: FakeRegistrar = FakeRegistrar()) -> TTSRemoteController {
    let r = TTSRemoteController(
        service: service,
        metadata: TTSNowPlayingMetadata(bookTitle: "Moby", author: "Melville", cover: nil),
        sink: sink, registrar: registrar)
    service.attachRemote(r)
    return r
}

@Suite("TTS audio session")
@MainActor
struct TTSAudioSessionTests {
    @Test func startSpeakingUsesPlaybackSpokenAudio() {
        let session = FakeSession()
        let service = makeService(session: session)
        service.startSpeaking(text: sampleText)
        #expect(session.category == .playback)
        #expect(session.mode == .spokenAudio)
        #expect(session.options == [])
        #expect(session.activeCalls == [true])
    }

    @Test func backgroundAudioModeDeclared() {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        #expect(modes?.contains("audio") == true)
    }
}

@Suite("TTS interruption policy")
@MainActor
struct TTSInterruptionPolicyTests {
    @Test func interruptionPausesThenResumesWhenSystemSaysSo() {
        let service = makeService()
        service.startSpeaking(text: sampleText)
        service.handleSessionEvent(.interruptionBegan)
        #expect(service.state == .paused)
        service.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(service.state == .speaking)
    }

    @Test func noResumeWithoutShouldResume() {
        let service = makeService()
        service.startSpeaking(text: sampleText)
        service.handleSessionEvent(.interruptionBegan)
        service.handleSessionEvent(.interruptionEnded(shouldResume: false))
        #expect(service.state == .paused)
    }

    @Test func userPausedBeforeInterruptionStaysPaused() {
        let service = makeService()
        service.startSpeaking(text: sampleText)
        service.pause()
        service.handleSessionEvent(.interruptionBegan)
        service.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(service.state == .paused)
    }

    @Test func userActionDuringInterruptionCancelsAutoResume() {
        let service = makeService()
        service.startSpeaking(text: sampleText)
        service.handleSessionEvent(.interruptionBegan)
        service.resume(); service.pause()
        service.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(service.state == .paused)
    }

    @Test func headphonesUnpluggedPausesAndStaysPaused() {
        let service = makeService()
        service.startSpeaking(text: sampleText)
        service.handleSessionEvent(.oldDeviceUnavailable)
        #expect(service.state == .paused)
        service.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(service.state == .paused)
    }

    @Test func notificationsParse() {
        let began = Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        #expect(TTSSessionEvent.parse(began) == .interruptionBegan)
        let ended = Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
        #expect(TTSSessionEvent.parse(ended) == .interruptionEnded(shouldResume: true))
        let unplug = Notification(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        #expect(TTSSessionEvent.parse(unplug) == .oldDeviceUnavailable)
        let other = Notification(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        #expect(TTSSessionEvent.parse(other) == .ignored)
    }
}

@Suite("TTS remote commands and now playing")
@MainActor
struct TTSRemoteControllerTests {
    @Test func commandsRegisteredOnlyWhileActive() {
        let service = makeService(); let reg = FakeRegistrar()
        _ = makeRemote(service, registrar: reg)
        #expect(reg.handlers == nil)
        service.startSpeaking(text: sampleText)
        #expect(reg.handlers != nil)
        service.stop()
        #expect(reg.handlers == nil)
    }

    @Test func playPauseToggleHandlers() {
        let service = makeService(); let remote = makeRemote(service)
        #expect(remote.handlePlay() == .noActionableNowPlayingItem)
        service.startSpeaking(text: sampleText)
        #expect(remote.handlePause() == .success); #expect(service.state == .paused)
        #expect(remote.handlePlay() == .success); #expect(service.state == .speaking)
        #expect(remote.handleToggle() == .success); #expect(service.state == .paused)
        #expect(remote.handleToggle() == .success); #expect(service.state == .speaking)
    }

    @Test func skipForwardAndBackBySentence() {
        let service = makeService(); let remote = makeRemote(service)
        service.startSpeaking(text: sampleText)
        #expect(remote.handleNext() == .success)
        #expect(service.currentOffsetUTF16 == 21)
        #expect(remote.handleNext() == .success)
        #expect(service.currentOffsetUTF16 == 46)
        #expect(remote.handlePrevious() == .success)
        #expect(service.currentOffsetUTF16 == 21)
        #expect(remote.handleNext() == .success)
        #expect(remote.handleNext() == .noSuchContent)
    }

    @Test func skipWhilePausedStaysPaused() {
        let service = makeService(); let remote = makeRemote(service)
        service.startSpeaking(text: sampleText); service.pause()
        #expect(remote.handleNext() == .success)
        #expect(service.state == .paused)
    }

    @Test func nowPlayingShowsBookAndUpdatesPerChapter() {
        let service = makeService(); let sink = FakeSink()
        let remote = makeRemote(service, sink: sink)
        remote.chapterLabel = { $0 < 30 ? "Section 1 of 2" : "Section 2 of 2" }
        service.startSpeaking(text: sampleText)
        #expect(sink.info?[MPMediaItemPropertyTitle] as? String == "Section 1 of 2")
        #expect(sink.info?[MPMediaItemPropertyAlbumTitle] as? String == "Moby")
        #expect(sink.info?[MPMediaItemPropertyArtist] as? String == "Melville")
        #expect(sink.info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.0)
        service.simulateWillSpeakRange(location: 40, length: 3, fromOffset: 0)
        #expect(sink.info?[MPMediaItemPropertyTitle] as? String == "Section 2 of 2")
        service.pause()
        #expect(sink.info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0)
        service.stop()
        #expect(sink.info == nil)
    }

    @Test func nowPlayingFallsBackToBookTitle() {
        let service = makeService(); let sink = FakeSink()
        _ = makeRemote(service, sink: sink)
        service.startSpeaking(text: sampleText)
        #expect(sink.info?[MPMediaItemPropertyTitle] as? String == "Moby")
    }
}

@Suite("TTS sentence navigator, keep-awake")
struct TTSMiscTests {
    @Test func previousWithinSentenceGoesToItsStart() {
        #expect(TTSSentenceNavigator.previousSentenceStart(in: sampleText, before: 45) == 21)
        #expect(TTSSentenceNavigator.previousSentenceStart(in: sampleText, before: 0) == 0)
    }

    @Test func screenNotHeldAwakeWhenBackgroundedWhileSpeaking() {
        let now = Date()
        for setting in [KeepAwakeSetting.always, .tenMinutes, .thirtyMinutes] {
            let policy = KeepAwakePolicy(setting: setting, readerVisible: true, appActive: false,
                                         isSpeaking: true, lastInteraction: now)
            #expect(!policy.shouldDisableIdleTimer(now: now))
        }
    }
}

@Suite("TTS session on resume and close (0232)")
@MainActor
struct TTSResumeAndCloseSessionTests {
    @Test func manualResumeAfterInterruptionReactivatesTheSession() {
        let session = FakeSession()
        let service = makeService(session: session)
        service.startSpeaking(text: sampleText)
        #expect(session.activeCalls == [true])
        service.handleSessionEvent(.interruptionBegan)
        // The interruption ends without asking us to resume.
        service.handleSessionEvent(.interruptionEnded(shouldResume: false))
        #expect(service.state == .paused)
        service.resume()
        #expect(service.state == .speaking)
        #expect(session.activeCalls == [true, true])
    }

    @Test func stopOnReaderCloseReleasesTheSessionAndGoesIdle() {
        var deactivations = 0
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            sessionDeactivator: { deactivations += 1 },
            audioSession: FakeSession(), synthesizerFactory: { MockSpeechSynthesizer() })
        _ = makeRemote(service)
        service.startSpeaking(text: sampleText)
        service.readerClosed()
        #expect(service.state == .idle)
        #expect(deactivations == 1)
        #expect(service.remote == nil)
    }

    @Test func readerPoppedNotificationStopsAndBlocksLaterStarts() {
        var deactivations = 0
        let center = NotificationCenter()
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            sessionDeactivator: { deactivations += 1 },
            audioSession: FakeSession(), notificationCenter: center,
            synthesizerFactory: { MockSpeechSynthesizer() })
        service.startSpeaking(text: sampleText)
        center.post(name: .readerPopped, object: nil)
        #expect(service.state == .idle)
        #expect(deactivations == 1)
        service.startReading(text: sampleText, fromOffset: 0)
        #expect(service.state == .idle)
    }

    @Test func viewDisappearingAloneDoesNotStop() {
        // A sheet over the reader fires onDisappear only; nothing is posted.
        let service = makeService(session: FakeSession())
        service.startSpeaking(text: sampleText)
        #expect(service.state == .speaking)
    }

    @Test func stopWhenAlreadyIdleLeavesTheSessionAlone() {
        var deactivations = 0
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            sessionDeactivator: { deactivations += 1 },
            audioSession: FakeSession(), synthesizerFactory: { MockSpeechSynthesizer() })
        service.stop()
        #expect(deactivations == 0)
    }
}
