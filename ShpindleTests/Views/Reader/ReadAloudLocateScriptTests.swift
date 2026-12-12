// Purpose: Task 0133 review r1 — the read-aloud page script run in a real web
// view: a sentence repeated inside one paragraph gets context that occurs once
// (so Readium's quote matching can't pick an earlier copy), and a spoken word
// under the read-aloud bar counts as off the page.
//
// @coordinates-with: ReadiumReaderCoordinator+ReadAloudFollow.swift, TTSFollowSpan.swift

#if canImport(UIKit)
import Testing
import Foundation
import WebKit
@testable import Shpindle

@MainActor
@Suite("Read-aloud page script (task 0133)", .serialized)
struct ReadAloudLocateScriptTests {

    private func load(_ body: String) async -> WKWebView {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let waiter = LocateLoadWaiter()
        webView.navigationDelegate = waiter
        let html = """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html, body { margin:0; padding:0; font-size:16px; }</style>
        </head><body>\(body)</body></html>
        """
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString(html, baseURL: nil)
        }
        return webView
    }

    private func place(
        _ webView: WKWebView, text: String, at offset: Int, covered: Double = 0
    ) async throws -> ReadAloudPlacement {
        let ns = text as NSString
        let compact = TTSCompactText(text: ns, section: NSRange(location: 0, length: ns.length))
        let span = try #require(TTSFollowSpan.make(in: ns, compact: compact, at: offset))
        let json = String(decoding: try JSONEncoder().encode(span), as: UTF8.self)
        let script = "(\(ReadiumReaderCoordinator.readAloudLocateScript))({\"span\": \(json), \"rtl\": false, \"covered\": \(covered)})"
        let reply = try await webView.locateString(script)
        let json2 = try #require(reply)
        return try #require(ReadAloudPlacement.parse(json2))
    }

    private func textContent(_ webView: WKWebView, _ selector: String) async throws -> String {
        try #require(try await webView.locateString("document.querySelector('\(selector)').textContent"))
    }

    private func occurrences(of needle: String, in haystack: String) -> [Int] {
        let ns = haystack as NSString
        var found: [Int] = []
        var from = 0
        while from < ns.length {
            let hit = ns.range(of: needle, range: NSRange(location: from, length: ns.length - from))
            guard hit.location != NSNotFound else { break }
            found.append(hit.location)
            from = hit.location + 1
        }
        return found
    }

    /// Review r1 P1 (3): three copies of a sentence in one paragraph, with the
    /// same 32 characters around each. The third is spoken: its quote with
    /// context must occur once, at the third copy.
    @Test func repeatedSentenceInOneElement_getsUniqueContext() async throws {
        let sentence = "The keeper counts the tide and writes it down in the book."
        let paragraph = "Opening words. " + Array(repeating: sentence, count: 3).joined(separator: " ") + " Closing words."
        let webView = await load("<p id=\"p\">\(paragraph)</p>")
        let third = (paragraph as NSString).range(of: sentence, options: .backwards).location
        let placement = try await place(webView, text: paragraph, at: third + 4)

        let quote = try #require(placement.sentence)
        #expect(quote.selector == "#p")
        #expect(quote.highlight == sentence)
        let full = try await textContent(webView, "#p")
        let hits = occurrences(of: quote.before + quote.highlight + quote.after, in: full)
        #expect(hits.count == 1)
        #expect(hits.first.map { $0 + (quote.before as NSString).length } == third)
        #expect(placement.position == .visible)
        // The word locator for a catch-up is unique too.
        let word = try #require(placement.word)
        #expect(occurrences(of: word.before + word.highlight + word.after, in: full).count == 1)
    }

    /// Review r2 P1 (1): a spoken word under the bar is still on this page:
    /// the placement says so (covered), and the step does not turn the page,
    /// so the word stays on the page that is shown once the bar is tucked away.
    @Test func wordUnderTheBar_staysOnThisPage_andIsVisibleOnceTheBarIsGone() async throws {
        let text = "Top line here. Bottom words here."
        let webView = await load("<p>Top line here.</p><p style=\"margin-top:700px\">Bottom words here.</p>")
        let bottom = (text as NSString).range(of: "Bottom").location
        let covered = try await place(webView, text: text, at: bottom, covered: 0.2)
        #expect(covered.position == .visible)
        #expect(covered.covered == true)
        #expect(ReadAloudFollowStep.decide(spoken: 0, shown: 0, placement: covered) == .stay)
        // With the bar collapsed (nothing covered) the same word is visible.
        let open = try await place(webView, text: text, at: bottom)
        #expect(open.position == .visible)
        #expect(open.covered != true)
        // The top of the page is not under the bar.
        let top = try await place(webView, text: text, at: 0, covered: 0.2)
        #expect(top.covered != true)
    }

    /// Review r2 P1 (2): context growth stops at 8192 characters. A sentence in
    /// the middle of a long run of copies is still not unique there: the quote
    /// says so, its underline is not drawn and a catch-up never jumps by it.
    @Test func contextCap_marksTheQuoteNotUnique() async throws {
        let sentence = "The keeper counts the tide."
        let paragraph = Array(repeating: sentence, count: 800).joined(separator: " ")
        let webView = await load("<p id=\"p\">\(paragraph)</p>")
        let middle = (sentence as NSString).length * 400 + 400
        let placement = try await place(webView, text: paragraph, at: middle + 4)
        let quote = try #require(placement.sentence)
        #expect(quote.unique == false)
        #expect(!quote.isUsable)
        #expect((quote.before as NSString).length >= 8192)
        let word = try #require(placement.word)
        #expect(!word.isUsable)
        // Speech three pages ahead with an unusable word locator: one page at a time.
        let ahead = ReadAloudPlacement(
            position: .after, pages: 3, atEnd: false, sentence: quote, word: word)
        #expect(ReadAloudFollowStep.decide(spoken: 0, shown: 0, placement: ahead) == .turnForward)
    }

    @Test func coveredFraction_isTheShareOfThePageUnderTheBar() {
        let page = CGRect(x: 0, y: 100, width: 390, height: 700)
        #expect(ReadiumReaderCoordinator.coveredFraction(pageFrame: page, barTop: 730) == 0.1)
        #expect(ReadiumReaderCoordinator.coveredFraction(pageFrame: page, barTop: 900) == 0)
        #expect(ReadiumReaderCoordinator.coveredFraction(pageFrame: page, barTop: nil) == 0)
        #expect(ReadiumReaderCoordinator.coveredFraction(pageFrame: page, barTop: 0) == 1)
    }

    /// Review r1 P1 (1, 2): every start and Stop makes older steps stale, and
    /// Stop cancels the queued step.
    @Test func followState_startAndStopInvalidateOlderSteps() {
        let state = ReadAloudFollowState()
        #expect(state.begin(revision: 1))
        let first = state.generation
        #expect(!state.begin(revision: 1))
        #expect(state.generation == first)
        let task = Task<Void, Never> { try? await Task.sleep(nanoseconds: 10_000_000_000) }
        state.task = task
        state.pending = 42
        state.end()
        #expect(task.isCancelled)
        #expect(state.pending == nil)
        #expect(state.generation != first)
        #expect(state.begin(revision: 2))
        #expect(ReadAloudFollowState.pageKey(nil) == nil)
    }
}

@MainActor
private final class LocateLoadWaiter: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resolve() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { resolve() }
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) { resolve() }
    private func resolve() {
        onFinish?()
        onFinish = nil
    }
}

private extension WKWebView {
    func locateString(_ js: String) async throws -> String? {
        try await withCheckedThrowingContinuation { done in
            evaluateJavaScript(js) { value, error in
                if let error { done.resume(throwing: error) } else { done.resume(returning: value as? String) }
            }
        }
    }
}
#endif
