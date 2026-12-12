import Foundation
import JavaScriptCore
import Testing
@testable import Shpindle

struct ReaderBridgeStateTests {
    private func body(
        instance: String = UUID().uuidString, generation: Int = 0, sequence: Int = 1, kind: String = "reflow"
    ) -> [String: Any] {
        [
            "v": 1, "kind": kind, "href": "/book/chapter.xhtml", "iid": instance,
            "gen": generation, "seq": sequence, "m": 1, "vw": 400, "vh": 600,
            "sw": 1200, "scrollX": 400, "lineHeight": NSNull(), "fontSize": 18,
        ]
    }

    @Test func olderGenerationIsDropped() throws {
        var state = ReaderBridgeState()
        _ = state.bump()
        #expect(state.decide(try #require(ReaderBridgeMessage(body: body()))) == .staleGeneration)
    }

    @Test func loadFromOlderGenerationIsAccepted() throws {
        var state = ReaderBridgeState()
        _ = state.bump()
        #expect(state.decide(try #require(ReaderBridgeMessage(body: body(kind: "load")))) == .accept)
    }

    @Test func duplicateAndOutOfOrderSequencesAreDropped() throws {
        var state = ReaderBridgeState()
        let instance = UUID().uuidString
        let second = try #require(ReaderBridgeMessage(body: body(instance: instance, sequence: 2)))
        let first = try #require(ReaderBridgeMessage(body: body(instance: instance, sequence: 1)))
        #expect(state.decide(second) == .accept)
        #expect(state.decide(second) == .duplicateSequence)
        #expect(state.decide(first) == .duplicateSequence)
    }

    @Test func sameHrefCanReloadWithSequenceOne() throws {
        var state = ReaderBridgeState()
        let original = try #require(ReaderBridgeMessage(body: body(sequence: 12)))
        let reloaded = try #require(ReaderBridgeMessage(body: body(kind: "load")))
        #expect(original.href == reloaded.href)
        #expect(state.decide(original) == .accept)
        #expect(state.decide(reloaded) == .accept)
        #expect(state.decide(original) == .duplicateSequence)
    }

    @Test func sequenceStorageRetainsThe64MostRecentInstances() throws {
        var state = ReaderBridgeState()
        let first = try #require(ReaderBridgeMessage(body: body()))
        let second = try #require(ReaderBridgeMessage(body: body()))
        #expect(state.decide(first) == .accept)
        #expect(state.decide(second) == .accept)
        for _ in 0..<63 {
            #expect(state.decide(try #require(ReaderBridgeMessage(body: body()))) == .accept)
        }
        #expect(state.instanceCount == 64)
        #expect(state.decide(second) == .duplicateSequence)
        #expect(state.decide(first) == .accept)
    }

    @Test func malformedFieldsAreIgnored() {
        for (key, value) in [
            ("gen", true), ("seq", 1.5), ("m", -1), ("m", 1.5), ("iid", "not a UUID"), ("sw", Double.infinity),
            ("lineHeight", "normal"), ("href", "/" + String(repeating: "x", count: 8192)),
        ] as [(String, Any)] {
            var invalid = body()
            invalid[key] = value
            #expect(ReaderBridgeMessage(body: invalid) == nil)
        }
    }

    @Test func setGenRepostsAfterAnEarlierReflowAndCannotRollBack() throws {
        let context = try makeDocument(seed: 2, randomByte: 11)
        #expect(try flush(context).kind == .load)
        context.evaluateScript("triggerResize()")
        let first = try flush(context)
        #expect(first.generation == 2)
        var state = ReaderBridgeState()
        for _ in 0..<3 { _ = state.bump() }
        #expect(state.decide(first) == .staleGeneration)

        context.evaluateScript("__vrBridge.setGen(3); __vrBridge.setGen(2);")
        let second = try flush(context)
        #expect(second.generation == 3)
        #expect(second.sequence == first.sequence + 1)
        #expect(second.instance == first.instance)
        #expect(state.decide(second) == .accept)
    }

    @Test func settingsWaitsForMutationAfterGenerationRepost() throws {
        let context = try makeDocument(seed: 1, randomByte: 44)
        let before = try flush(context)
        context.evaluateScript("__vrBridge.setGen(2)")
        let repost = try flush(context)
        #expect(repost.generation == 2)
        #expect(repost.fontSize == before.fontSize)
        #expect(!repost.hasLayoutChange(since: before))
        #expect(!repost.hasLayoutChange(since: nil))

        context.evaluateScript("fontSize = '22px'; triggerMutation()")
        let changed = try flush(context)
        #expect(changed.generation == repost.generation)
        #expect(changed.fontSize == 22)
        #expect(changed.hasLayoutChange(since: before))
    }

    @Test func settingsAcceptsRepostedMutationAndResetsCounterForNewDocument() throws {
        let context = try makeDocument(seed: 1, randomByte: 55)
        _ = try flush(context)
        context.evaluateScript("triggerResize(); triggerResize()")
        let baseline = try flush(context)
        context.evaluateScript("triggerMutation()")
        let earlyMutation = try flush(context)
        #expect(earlyMutation.generation == 1)

        context.evaluateScript("__vrBridge.setGen(2)")
        let repost = try flush(context)
        #expect(repost.generation == 2)
        #expect(repost.mutationCount == earlyMutation.mutationCount)
        #expect(repost.hasLayoutChange(since: baseline))

        let replacement = try flush(makeDocument(seed: 2, randomByte: 66))
        #expect(replacement.mutationCount < baseline.mutationCount)
        #expect(replacement.hasLayoutChange(since: baseline))
    }

    @Test func newDocumentUsesItsSeedAndStartsItsOwnSequence() throws {
        let before = try makeDocument(seed: 1, randomByte: 22)
        _ = try flush(before)
        before.evaluateScript("__vrBridge.setGen(2)")
        let old = try flush(before)
        let new = try flush(makeDocument(seed: 2, randomByte: 33))
        var state = ReaderBridgeState()
        _ = state.bump()
        _ = state.bump()
        #expect(old.href == new.href)
        #expect(old.instance != new.instance)
        #expect(new.sequence == 1)
        #expect(new.generation == 2)
        #expect(state.decide(old) == .accept)
        #expect(state.decide(new) == .accept)
    }

    private func makeDocument(seed: Int, randomByte: Int) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        const frames = [], messages = [], window = globalThis;
        const location = { pathname: "/book/chapter.xhtml" };
        const crypto = { getRandomValues: bytes => bytes.fill(\(randomByte)) };
        const document = {
            documentElement: { scrollWidth: 1200 },
            querySelector: () => ({}),
            fonts: { ready: { then: callback => callback() } }
        };
        let fontSize = "18px";
        const getComputedStyle = () => ({ lineHeight: "normal", fontSize });
        const requestAnimationFrame = callback => frames.push(callback);
        class ResizeObserver {
            constructor(callback) { this.callback = callback; }
            observe() { window.triggerResize = this.callback; this.callback(); }
        }
        class MutationObserver {
            constructor(callback) { window.triggerMutation = callback; }
            observe() {}
        }
        window.innerWidth = 400;
        window.innerHeight = 600;
        window.webkit = { messageHandlers: { shpindleBridge: { postMessage: message => messages.push(message) } } };
        window.addEventListener = () => {};
        """)
        context.evaluateScript(ReaderBridge.source(generation: seed))
        return context
    }

    private func flush(_ context: JSContext) throws -> ReaderBridgeMessage {
        let value = context.evaluateScript("frames.shift()(); frames.shift()(); messages.shift()")
        let dictionary = try #require(value?.toDictionary())
        return try #require(ReaderBridgeMessage(body: dictionary))
    }
}
