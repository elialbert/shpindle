// Purpose: Task 0184 — the EPUB page script's selection-message throttle
// (`readium.selectionThrottle`), run from the shipped Readium bundle in a web
// view with a fake clock: a new selection posts at once, a single change posts
// once, a drag posts at most every 50 ms and always posts its final state.
//
// @coordinates-with: Readium/Sources/Navigator/EPUB/Scripts/src/throttle.js,
//   Readium/Sources/Navigator/EPUB/Scripts/src/utils.js

#if canImport(UIKit)
import Testing
import Foundation
import WebKit
import ReadiumNavigator

@MainActor
@Suite("Task 0184 — EPUB selection-message throttle", .serialized)
struct SelectionThrottleScriptTests {

    /// Runs `scenario` against a throttle with a 50 ms interval on a fake clock.
    /// The scenario sees `call()` (a selection change), `advance(ms)` and `now`;
    /// returns the fake times at which the throttle posted.
    private func postTimes(_ scenario: String, throwing: Bool = false) async throws -> [Double] {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let waiter = ThrottleLoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString("<!DOCTYPE html><html><body><p>text</p></body></html>", baseURL: nil)
        }
        // The bundle posts to the navigator's message handlers as it loads;
        // this page has none, so give it ones that drop the messages.
        _ = try await webView.evaluateJavaScript("""
            window.webkit = { messageHandlers: new Proxy({}, { get: () => ({ postMessage() {} }) }) };1
            """)
        _ = try await webView.evaluateJavaScript(ReadiumPageScripts.reflowable + ";1")
        let script = """
        (() => {
          let now = 0;
          let timers = [];
          const posts = [];
          const set = (f, ms) => { const t = { f, at: now + ms }; timers.push(t); return t; };
          const advance = (ms) => {
            const end = now + ms;
            for (;;) {
              timers.sort((a, b) => a.at - b.at);
              const t = timers[0];
              if (!t || t.at > end) break;
              timers.shift();
              now = t.at;
              try { t.f(); } catch (e) {} // as a real timer: the error stays in its task
            }
            now = end;
          };
          const post = \(throwing
              ? "(boom) => { if (boom) { throw new Error('boom'); } posts.push(now); }"
              : "() => posts.push(now)")
          const call = readium.selectionThrottle(50, post, { set });
          \(scenario)
          return JSON.stringify(posts);
        })()
        """
        let json = try #require(try await webView.evaluateJavaScript(script) as? String)
        return try JSONDecoder().decode([Double].self, from: Data(json.utf8))
    }

    @Test("A new selection (one change after a quiet spell) posts at once, and only once")
    func singleChangePostsOnce() async throws {
        let posts = try await postTimes("call(); advance(500);")
        #expect(posts == [0])
    }

    @Test("A drag posts at most every 50 ms while it moves, then its final state")
    func dragIsThrottledAndEndsWithFinalState() async throws {
        // A change every 16 ms from 0 to 160 ms (a handle drag), then nothing.
        let posts = try await postTimes(
            "for (let t = 0; t <= 160; t += 16) { advance(t - now); call(); } advance(500);"
        )
        #expect(posts == [0, 50, 100, 150, 200])
    }

    @Test("Once quiet, the next change posts at once again")
    func nextSelectionAfterQuietPostsAtOnce() async throws {
        let posts = try await postTimes("call(); advance(10); call(); advance(300); call(); advance(300);")
        #expect(posts == [0, 50, 310])
    }

    @Test("A post that throws (an odd selection in a book) does not stop later posts")
    func throwingPostDoesNotWedge() async throws {
        // `call(true)` throws inside the post, on the leading edge and on a tick.
        let posts = try await postTimes("""
            const tryCall = (boom) => { try { call(boom); } catch (e) {} };
            tryCall(true); advance(10); call(true); advance(300);
            call(false); advance(10); call(false); advance(300);
            """, throwing: true)
        #expect(posts == [310, 360])
    }
}

private final class ThrottleLoadWaiter: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?()
        onFinish = nil
    }
}
#endif
