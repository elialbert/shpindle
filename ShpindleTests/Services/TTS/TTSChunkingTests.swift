import Testing
import Foundation
@testable import Shpindle

@MainActor
@Suite("TTS chunked speaking (task 0116 crash fix)")
struct TTSChunkingTests {
    private func make() -> (TTSService, MockSpeechSynthesizer) {
        let mock = MockSpeechSynthesizer()
        let s = TTSService(preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() }, synthesizerFactory: { mock })
        return (s, mock)
    }

    private static var megabyte: String {
        let para = (0..<30).map { "Sentence number \($0) of the paragraph goes here." }.joined(separator: " ")
        var out = ""
        while out.utf8.count < 1_000_000 { out += para + "\n\n" }
        return out
    }

    @Test func oneMegabyteIsSpokenInBoundedUtterancesCoveringAllText() {
        let (s, mock) = make()
        let text = Self.megabyte
        s.startSpeaking(text: text)
        var guardCount = 0
        while s.state == .speaking, guardCount < 10_000 {
            #expect((mock.lastUtteranceText ?? "").utf16.count <= TTSChunker.maxChunkLength)
            s.handleChunkFinished()
            guardCount += 1
        }
        #expect(s.state == .idle)
        #expect(mock.spoken.count > 100)
        #expect(mock.spoken.map(\.text).joined() == text)
    }

    @Test func offsetsMapAcrossChunkBoundaries() {
        let (s, mock) = make()
        let text = Self.megabyte
        s.startSpeaking(text: text)
        s.handleChunkFinished()
        let first = mock.spoken[0].text.utf16.count
        s.simulateWillSpeakRange(location: 5, length: 3, fromOffset: first)
        #expect(s.currentOffsetUTF16 == first + 5)
        #expect(mock.spoken[1].text == String(text.utf16.dropFirst(first).prefix(mock.spoken[1].text.utf16.count))!)
    }

    @Test func startingMidTextChunksFromThatOffset() {
        let (s, mock) = make()
        let text = Self.megabyte
        s.startSpeaking(text: text, fromOffset: 500_000)
        let t = mock.spoken[0].text
        #expect(t == String(text.utf16.dropFirst(500_000).prefix(t.utf16.count))!)
    }

    @Test func chunkEndPrefersParagraphThenSentenceAndNeverSplitsSurrogates() {
        let para = ("word " as String).padding(toLength: 2000, withPad: "word ", startingAt: 0) + "\n\n" + String(repeating: "x", count: 5000)
        #expect(TTSChunker.chunkEnd(in: para as NSString, from: 0) == 2002)
        let emoji = String(repeating: "😀", count: 4000)
        let end = TTSChunker.chunkEnd(in: emoji as NSString, from: 0)
        #expect(end % 2 == 0 && end > 0 && end <= TTSChunker.maxChunkLength)
        let cjk = String(repeating: "你好。", count: 2000)
        #expect(TTSChunker.chunkEnd(in: cjk as NSString, from: 0) % 3 == 0)
    }

    @Test func pauseAndStopWorkBetweenChunks() {
        let (s, mock) = make()
        s.startSpeaking(text: Self.megabyte)
        s.handleChunkFinished()
        s.pause()
        #expect(s.state == .paused)
        s.resume()
        #expect(s.state == .speaking)
        s.stop()
        s.handleChunkFinished()
        #expect(s.state == .idle)
        #expect(mock.spoken.count == 2)
    }
}
