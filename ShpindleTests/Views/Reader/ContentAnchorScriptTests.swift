// Purpose: Task 0173 — Readium's content-anchor page script in a real web view:
// the normalized text it counts in, saving the first visible character of a
// paginated page and finding that page again, repairing an anchor whose text
// moved, ignoring the elements the reader itself adds to a chapter, the sticky
// anchor that reported locations carry, and that a saved or synced locator
// keeps the anchor.
//
// @coordinates-with: Readium/Sources/Navigator/EPUB/Assets/Static/scripts/readium-anchor.js,
//   Readium/Sources/Navigator/EPUB/ContentAnchor.swift

#if canImport(UIKit)
import Testing
import Foundation
import WebKit
import UIKit
import ReadiumShared
import ReadiumNavigator
@testable import Shpindle

@MainActor
@Suite("Content-anchor page script (task 0173)", .serialized)
struct ContentAnchorScriptTests {
    /// The window of the test before, hidden when the next one loads.
    private static var window: UIWindow?

    /// A page laid out in screen-wide columns, as ReadiumCSS paginates.
    private func load(_ body: String, width: CGFloat = 390, height: CGFloat = 600,
                      fontSize: Int = 18) async throws -> WKWebView {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        // On screen, so animation frames run (the script settles on them).
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        Self.window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = webView.frame
        window.addSubview(webView)
        window.isHidden = false
        Self.window = window
        let waiter = AnchorLoadWaiter()
        webView.navigationDelegate = waiter
        let html = """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html { height: 100vh; margin: 0; padding: 0; column-width: 100vw; column-gap: 0;
               column-fill: auto; overflow-x: scroll; font-size: \(fontSize)px; }
        body { margin: 0; padding: 20px 16px; }
        p { margin: 0 0 0.5em 0; }
        </style>
        </head><body>\(body)</body></html>
        """
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString(html, baseURL: nil)
        }
        _ = try await webView.evaluateJavaScript(ContentAnchor.scriptSource + ";1")
        // A web view put on screen resets its scroll once it first lays out.
        _ = try await webView.callAsyncJavaScript("await __vrAnchor.settle()", contentWorld: .page)
        try await Task.sleep(for: .milliseconds(300))
        return webView
    }

    private func call(_ webView: WKWebView, _ script: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
    }

    /// Pages as the reader turns them: the scroll view moves, the page follows.
    private func scroll(_ webView: WKWebView, toPage page: Int) async throws {
        let width = webView.scrollView.bounds.width
        webView.scrollView.setContentOffset(CGPoint(x: CGFloat(page) * width, y: 0), animated: false)
        for _ in 0..<100 {
            if let x = try await call(webView, "return Math.round(scrollX / innerWidth)") as? Int, x == page { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("page \(page) never scrolled into view")
    }

    private func paragraphs(_ count: Int) -> String {
        (1...count).map { n in
            "<p>Paragraph \(n) says something   about\n the <em>quick</em> fox, number \(n) of \(count).</p>"
        }.joined(separator: "\n")
    }

    @Test func textIsNormalizedWithOneCharacterPerReplacedElement() async throws {
        let webView = try await load("<p>Hello   <b>wo</b>rld\n</p>\n<p>a<img src=\"x.png\" width=\"10\" height=\"10\">b</p>")
        let text = try #require(try await call(webView, "return __vrAnchor.text()") as? String)
        #expect(text == "Hello world a\u{FFFC}b")
    }

    @Test func readerElementsAreNotPartOfTheText() async throws {
        let webView = try await load("<p>Alpha beta</p>")
        let before = try #require(try await call(webView, "return __vrAnchor.text()") as? String)
        _ = try await call(webView, """
            const v = document.createElement('div'); v.id = 'readium-virtual-page'; v.textContent = '\\u200b';
            document.body.appendChild(v);
            const g = document.createElement('div'); g.dataset.group = 'highlights'; g.textContent = 'deco';
            document.body.appendChild(g);
            const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); s.id = 'vr-ll-dim-host';
            document.body.appendChild(s);
            return 1
            """)
        let after = try #require(try await call(webView, "return __vrAnchor.text()") as? String)
        #expect(after == before)
    }

    @Test func captureOnAPageResolvesBackToThatPage() async throws {
        let webView = try await load(paragraphs(120))
        let count = try #require(try await call(webView,
            "return Math.round(document.scrollingElement.scrollWidth / innerWidth)") as? Int)
        #expect(count > 4)
        for page in [1, count / 2, count - 1] {
            try await scroll(webView, toPage: page)
            let captured = try #require(try await call(webView, "return __vrAnchor.capture()") as? [String: Any])
            let anchor = try #require(ContentAnchor(json: captured))
            #expect(anchor.offset > 0)
            // The character before the anchor is on the previous page, the anchor on this one.
            let check = try #require(try await call(webView,
                "return __vrAnchor.check(a)", arguments: ["a": anchor.json]) as? [String: Any])
            #expect(check["visible"] as? Bool == true, "page \(page): \(check)")
            #expect(check["firstVisible"] as? Int == anchor.offset, "page \(page): \(check)")
            try await scroll(webView, toPage: 0)
            let resolved = try #require(try await call(webView,
                "return __vrAnchor.resolve(a)", arguments: ["a": anchor.json]) as? [String: Any])
            #expect(resolved["page"] as? Int == page)
            #expect(resolved["mode"] as? String == "exact")
        }
    }

    @Test func anchorFollowsItsTextToANewLayout() async throws {
        let webView = try await load(paragraphs(120))
        try await scroll(webView, toPage: 5)
        let anchor = try #require(ContentAnchor(json:
            try await call(webView, "return __vrAnchor.capture()")))
        // Bigger type: the same text is now on a later page.
        _ = try await call(webView, "document.documentElement.style.fontSize = '24px'; return 1")
        let resolved = try #require(try await call(webView,
            "return __vrAnchor.resolve(a)", arguments: ["a": anchor.json]) as? [String: Any])
        let page = try #require(resolved["page"] as? Int)
        #expect(page > 5)
        try await scroll(webView, toPage: page)
        let check = try #require(try await call(webView,
            "return __vrAnchor.check(a)", arguments: ["a": anchor.json]) as? [String: Any])
        #expect(check["visible"] as? Bool == true)
    }

    @Test func movedTextIsFoundFromItsContext() async throws {
        let webView = try await load(paragraphs(60))
        try await scroll(webView, toPage: 3)
        let anchor = try #require(ContentAnchor(json:
            try await call(webView, "return __vrAnchor.capture()")))
        _ = try await call(webView,
            "const p = document.createElement('p'); p.textContent = 'An inserted sentence.'; document.body.prepend(p); return 1")
        let resolved = try #require(try await call(webView,
            "return __vrAnchor.resolve(a)", arguments: ["a": anchor.json]) as? [String: Any])
        #expect(resolved["mode"] as? String == "context")
        #expect(resolved["offset"] as? Int == anchor.offset + "An inserted sentence.".count)
    }

    @Test func untrustedAnchorFieldsAreBounded() {
        #expect(ContentAnchor(json: ["v": 1, "offset": -1, "length": 3, "prefix": "", "suffix": ""]) == nil)
        #expect(ContentAnchor(json: ["v": 2, "offset": 1, "length": 3, "prefix": "", "suffix": ""]) == nil)
        #expect(ContentAnchor(json: ["v": 1, "offset": true, "length": 3, "prefix": "", "suffix": ""]) == nil)
        #expect(ContentAnchor(json: ["v": 1, "offset": 1, "length": 3,
                                     "prefix": String(repeating: "x", count: 65), "suffix": ""]) == nil)
        #expect(ContentAnchor(json: ["v": 1, "offset": 1, "length": 3, "prefix": "ab", "suffix": "cd"]) != nil)
    }

    @Test func anchorRidesInTheLocatorJSON() throws {
        let anchor = try #require(ContentAnchor(offset: 1234, length: 99_000, prefix: "the end of a", suffix: " line"))
        let locator = anchor.attached(to: .init(
            href: try #require(AnyURL(string: "c1.xhtml")), mediaType: .xhtml,
            locations: .init(progression: 0.25)))
        let json = try locator.jsonString()
        let decoded = try #require(try ReadiumShared.Locator(jsonString: json))
        #expect(ContentAnchor(locator: decoded) == anchor)
        #expect(decoded.locations.progression == 0.25)
        #expect(ContentAnchor(locator: ContentAnchor.removed(from: decoded)) == nil)
    }

    /// A reported location carries the sticky anchor until the reader moves:
    /// a relayout puts its page back, and only after `unstick` (a turn, a
    /// drag, a jump) does `current` take the new top of the page.
    @Test func currentAnchorSticksUntilTheReaderMoves() async throws {
        let webView = try await load(paragraphs(120))
        try await scroll(webView, toPage: 5)
        let first = try #require(ContentAnchor(json: try await call(webView, "return __vrAnchor.current().anchor")))
        // Bigger type: the relayout moves the text to a later page, and the
        // sticky anchor follows it there.
        _ = try await call(webView, "document.documentElement.style.fontSize = '24px'; return 1")
        _ = try await call(webView, "await __vrAnchor.settle(); await __vrAnchor.settle(); return 1")
        let check = try #require(try await call(webView,
            "return __vrAnchor.check(a)", arguments: ["a": first.json]) as? [String: Any])
        #expect(check["visible"] as? Bool == true, "\(check)")
        #expect(check["current"] as? Int ?? 0 > 5)
        #expect(ContentAnchor(json: try await call(webView, "return __vrAnchor.current().anchor")) == first)
        // The reader turns: the next location is the new page's.
        _ = try await call(webView, "__vrAnchor.unstick(); return 1")
        let page = try #require(check["current"] as? Int)
        try await scroll(webView, toPage: page + 1)
        let turned = try #require(ContentAnchor(json: try await call(webView, "return __vrAnchor.current().anchor")))
        #expect(turned.offset > first.offset)
    }

    /// A web view that draws nothing gets no animation frames: the settle
    /// must still end (Readium waits on it before showing a chapter).
    @Test func settleEndsWithoutAnimationFrames() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let waiter = AnchorLoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString("<html><body><p>Off screen.</p></body></html>", baseURL: nil)
        }
        _ = try await webView.evaluateJavaScript(ContentAnchor.scriptSource + ";1")
        let started = ContinuousClock.now
        _ = try await call(webView, "await __vrAnchor.settle(); return 1")
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    /// The saved envelope and the synced position keep the anchor: the local
    /// store keeps the whole locator JSON, and sync normalizes only the
    /// numbers it knows (the server stores the JSON as it is).
    @Test func savedAndSyncedPositionsKeepTheAnchor() throws {
        let anchor = try #require(ContentAnchor(offset: 4321, length: 50_000, prefix: "before ", suffix: "after"))
        let locator = anchor.attached(to: .init(
            href: try #require(AnyURL(string: "OEBPS/c1.xhtml")), mediaType: .xhtml,
            locations: .init(progression: 0.4, totalProgression: 0.2)))
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "a", count: 64), fileByteCount: 10, format: .epub)
        let envelope = try #require(ReadiumEPUBReaderViewModel.makeShpindleLocator(
            from: locator, fingerprintKey: fingerprint.canonicalKey, fingerprint: fingerprint, originalFormat: .epub))
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))
        #expect(ContentAnchor(locator: restored) == anchor)

        let json = try #require(try locator.jsonString().data(using: .utf8))
        let synced = try #require(ShpindexPositionLocator.normalize(json))
        let pulled = try #require(try ReadiumShared.Locator(jsonString: String(decoding: synced, as: UTF8.self)))
        #expect(ContentAnchor(locator: pulled) == anchor)
        #expect(pulled.locations.progression == 0.4)

        // A synced Go jump maps the offer through the legacy locator, which
        // has no anchor; the offer's JSON brings it back for the same chapter.
        let spine = ["OEBPS/c1.xhtml", "OEBPS/c2.xhtml"]
        let legacy = ReadiumShared.Locator(
            href: try #require(AnyURL(string: "OEBPS/c1.xhtml")), mediaType: .xhtml,
            locations: .init(progression: 0.4))
        let jump = ReadiumEPUBReaderViewModel.attachingContentAnchor(from: synced, to: legacy, readingOrder: spine)
        #expect(ContentAnchor(locator: jump) == anchor)
        let other = ReadiumShared.Locator(
            href: try #require(AnyURL(string: "OEBPS/c2.xhtml")), mediaType: .xhtml,
            locations: .init(progression: 0.4))
        #expect(ContentAnchor(locator: ReadiumEPUBReaderViewModel.attachingContentAnchor(
            from: synced, to: other, readingOrder: spine)) == nil)
    }
}

@MainActor
private final class AnchorLoadWaiter: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?()
        onFinish = nil
    }
}
#endif
