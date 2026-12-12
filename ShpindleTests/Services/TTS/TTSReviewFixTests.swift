import Testing
import Foundation
import AVFoundation
@testable import Shpindle

/// PR 127 review round 1: utterance identity, pause at chunk boundary,
/// chunker progress guarantee, interruption flag, remote teardown.
@MainActor
@Suite("TTS review fixes (task 0116)")
struct TTSReviewFixTests {
    private func make() -> (TTSService, MockSpeechSynthesizer) {
        let mock = MockSpeechSynthesizer()
        let s = TTSService(preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() }, synthesizerFactory: { mock })
        return (s, mock)
    }
    private var longText: String {
        String(repeating: "A fairly ordinary sentence for reading aloud. ", count: 400)
    }
    private func settle() async { for _ in 0..<50 { await Task.yield() } }
    private func finish(_ s: TTSService, _ u: AVSpeechUtterance) async {
        s.speechSynthesizer(AVSpeechSynthesizer(), didFinish: u); await settle()
    }

    @Test func staleDidFinishFromOldUtteranceIsIgnored() async {
        let (s, mock) = make()
        s.startSpeaking(text: longText)
        s.startSpeaking(text: longText, fromOffset: 100)
        let before = mock.spokenUtterances.count
        await finish(s, mock.spokenUtterances[0])      // outgoing utterance
        #expect(mock.spokenUtterances.count == before)
        #expect(s.state == .speaking)
    }

    @Test func didFinishOfActiveChunkAdvances() async {
        let (s, mock) = make()
        s.startSpeaking(text: longText)
        await finish(s, mock.spokenUtterances[0])
        #expect(mock.spokenUtterances.count == 2)
    }

    @Test func staleWillSpeakRangeCannotMoveOffsetAfterChunkSwitch() async {
        let (s, mock) = make()
        s.startSpeaking(text: longText)
        let first = mock.spokenUtterances[0]
        await finish(s, first)
        let offset = s.currentOffsetUTF16
        s.speechSynthesizer(AVSpeechSynthesizer(), willSpeakRangeOfSpeechString: NSRange(location: 3, length: 2), utterance: first)
        await settle()
        #expect(s.currentOffsetUTF16 == offset)
        s.speechSynthesizer(AVSpeechSynthesizer(), willSpeakRangeOfSpeechString: NSRange(location: 3, length: 2), utterance: mock.spokenUtterances[1])
        await settle()
        #expect(s.currentOffsetUTF16 == mock.spokenUtterances[0].speechString.utf16.count + 3)
    }

    @Test func staleCancelDoesNotClearState() async {
        let (s, mock) = make()
        s.startSpeaking(text: longText)
        s.startSpeaking(text: longText, fromOffset: 50)
        s.speechSynthesizer(AVSpeechSynthesizer(), didCancel: mock.spokenUtterances[0])
        await settle()
        #expect(s.state == .speaking)
    }

    @Test func chunkFinishingWhilePausedStaysPausedAndResumesWithNextChunk() async {
        let (s, mock) = make()
        s.startSpeaking(text: longText)
        s.pause()
        await finish(s, mock.spokenUtterances[0])
        #expect(s.state == .paused)
        #expect(mock.spokenUtterances.count == 1)
        s.resume()
        #expect(s.state == .speaking)
        #expect(mock.spokenUtterances.count == 2)
    }

    @Test func chunkerAlwaysProgressesOnOversizedGrapheme() {
        let text = "a" + String(repeating: "\u{0301}", count: 4000)
        let ns = text as NSString
        var pos = 0, steps = 0
        while pos < ns.length {
            let end = TTSChunker.chunkEnd(in: ns, from: pos)
            #expect(end > pos)
            pos = end; steps += 1
            if steps > 100 { break }
        }
        #expect(pos == ns.length)
    }

    @Test func manualPauseDuringInterruptionPreventsAutoResume() {
        let (s, _) = make()
        s.startSpeaking(text: longText)
        s.handleSessionEvent(.interruptionBegan)
        #expect(s.state == .paused)
        s.pause()   // user pauses while already paused by the interruption
        s.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(s.state == .paused)
    }

    @Test func unplugDuringInterruptionPreventsAutoResume() {
        let (s, _) = make()
        s.startSpeaking(text: longText)
        s.handleSessionEvent(.interruptionBegan)
        s.handleSessionEvent(.oldDeviceUnavailable)
        s.handleSessionEvent(.interruptionEnded(shouldResume: true))
        #expect(s.state == .paused)
    }

    @Test func detachingRemoteTearsDownTargetsAndInfo() {
        let (s, _) = make()
        let sink = TeardownSink(), reg = TeardownRegistrar()
        let r = TTSRemoteController(service: s, metadata: TTSNowPlayingMetadata(bookTitle: "B", author: nil, cover: nil), sink: sink, registrar: reg)
        s.attachRemote(r)
        s.startSpeaking(text: longText)
        #expect(reg.registered)
        #expect(sink.info != nil)
        s.attachRemote(nil)
        #expect(!reg.registered)
        #expect(sink.info == nil)
    }
}

private final class TeardownSink: NowPlayingSink { var info: [String: Any]? }
@MainActor
private final class TeardownRegistrar: RemoteCommandRegistering {
    var registered = false
    func register(_ h: TTSRemoteHandlers) { registered = true }
    func unregister() { registered = false }
}

@MainActor
@Suite("TTS utterance identity without retained utterances")
struct TTSUtteranceIdentityTests {
    /// Stale callbacks must be rejected even when the test (like the system) keeps
    /// no reference to old utterances, so addresses can be reused.
    @Test func staleCallbacksRejectedWhenOldUtterancesAreNotRetained() async {
        let mock = MockSpeechSynthesizer()
        let s = TTSService(preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() }, synthesizerFactory: { mock })
        let text = String(repeating: "A fairly ordinary sentence for reading aloud. ", count: 400)
        for i in 0..<200 {
            s.startSpeaking(text: text, fromOffset: i)
            // Deliver a callback for a throwaway utterance that is freed right away.
            s.speechSynthesizer(AVSpeechSynthesizer(), didFinish: AVSpeechUtterance(string: "x"))
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(s.state == .speaking)
        #expect(mock.spokenUtterances.count == 200)   // no stale finish advanced a chunk
    }
}
