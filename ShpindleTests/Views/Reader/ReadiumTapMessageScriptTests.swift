// Purpose: Task 0206 — the EPUB page script's tap message (gestures.js
// `onClick`), run from the shipped Readium bundle in a web view. A tap on the
// page margin hits `<body>`; the message must not carry the tapped element's
// markup (it used to post `event.target.outerHTML`, the whole chapter, on every
// page-turn tap, which the navigator never read). Links still report the
// interactive element the navigator needs for footnotes.
//
// @coordinates-with: Readium/Sources/Navigator/EPUB/Scripts/src/gestures.js

#if canImport(UIKit)
import Testing
import Foundation
import WebKit
import ReadiumNavigator

@MainActor
@Suite("Task 0206 — EPUB tap message stays small", .serialized)
struct ReadiumTapMessageScriptTests {

    /// Loads a long chapter with the bundle, clicks `selector`, and returns
    /// the `tap` messages the page posted, as JSON strings.
    private func tapMessages(clicking selector: String) async throws -> [String] {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let waiter = TapLoadWaiter()
        webView.navigationDelegate = waiter
        let paragraph = "<p>" + String(repeating: "Lorem ipsum dolor sit amet. ", count: 40) + "</p>"
        let body = String(repeating: paragraph, count: 200)
            + "<p><a id=\"note\" href=\"#n1\">1</a></p>"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString("<!DOCTYPE html><html><body>\(body)</body></html>", baseURL: nil)
        }
        _ = try await webView.evaluateJavaScript("""
            window.__taps = [];
            window.webkit = { messageHandlers: new Proxy({}, { get: (_, name) => ({ postMessage(m) {
              if (name === 'tap') { window.__taps.push(JSON.stringify(m)); }
            } }) }) };1
            """)
        _ = try await webView.evaluateJavaScript(ReadiumPageScripts.reflowable + ";1")
        // The bundle wires its listeners on DOMContentLoaded, which has passed.
        let json = try #require(try await webView.evaluateJavaScript("""
            window.dispatchEvent(new Event('DOMContentLoaded'));
            document.querySelector('\(selector)').dispatchEvent(
              new MouseEvent('click', { bubbles: true, cancelable: true, clientX: 370, clientY: 300 }));
            JSON.stringify(window.__taps)
            """) as? String)
        return try JSONDecoder().decode([String].self, from: Data(json.utf8))
    }

    @Test("A margin tap (on <body>) posts a small message, not the chapter's markup")
    func marginTapPostsNoMarkup() async throws {
        let messages = try await tapMessages(clicking: "body")
        let message = try #require(messages.first)
        #expect(messages.count == 1)
        // The chapter is ~230 KB of markup; the point and flags are a few dozen bytes.
        #expect(message.utf8.count < 1_000, "tap message is \(message.utf8.count) bytes")
        #expect(!message.contains("Lorem ipsum"))
    }

    @Test("A tap on a link still reports the link as the interactive element")
    func linkTapKeepsInteractiveElement() async throws {
        let messages = try await tapMessages(clicking: "#note")
        let message = try #require(messages.first)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])
        let interactive = try #require(object["interactiveElement"] as? String)
        #expect(interactive.contains("href=\"#n1\""))
        #expect((object["x"] as? Double) != nil && (object["y"] as? Double) != nil)
    }
}

private final class TapLoadWaiter: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?()
        onFinish = nil
    }
}
#endif
