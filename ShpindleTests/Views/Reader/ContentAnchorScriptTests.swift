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
        // `settle` gives up after a second, which a loaded host can use up: wait
        // until the columns and the scroll position have stopped changing.
        try await waitForStableLayout(webView)
        return webView
    }

    private func call(_ webView: WKWebView, _ script: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
    }

    /// Waits (up to `seconds`) for `condition`, polling with a short pause; the
    /// deadline only bounds a real hang, a loaded host takes many seconds here.
    private func waitUntil(_ seconds: Double = 60, _ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// The columns' size and the page on screen unchanged over several polls.
    private func waitForStableLayout(_ webView: WKWebView) async throws {
        var last = ""
        var same = 0
        let stable = try await waitUntil {
            let key = try await self.call(webView, """
                return [innerWidth, innerHeight, document.scrollingElement.scrollWidth, scrollX].join(":")
                """) as? String ?? ""
            guard !key.isEmpty else { same = 0; return false }   // no reading is not a stable one
            same = key == last ? same + 1 : 0
            last = key
            return same >= 5
        }
        #expect(stable, "layout never settled: \(last)")
    }

    /// Pages as the reader turns them: the scroll view moves, the page follows.
    private func scroll(_ webView: WKWebView, toPage page: Int) async throws {
        let width = webView.scrollView.bounds.width
        let arrived = try await waitUntil {
            // Set again on each poll: a layout in flight can reset the offset.
            webView.scrollView.setContentOffset(CGPoint(x: CGFloat(page) * width, y: 0), animated: false)
            return try await self.call(webView, "return Math.round(scrollX / innerWidth)") as? Int == page
        }
        #expect(arrived, "page \(page) never scrolled into view")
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

    /// Task 0252: a new anchor sticks only when it was read on the page of the
    /// progression it is reported with.
    @Test func anchorOfAnotherPageThanTheProgressionDoesNotStick() async throws {
        let webView = try await load(paragraphs(120))
        let count = try #require(try await call(webView,
            "return Math.round(document.scrollingElement.scrollWidth / innerWidth)") as? Int)
        try await scroll(webView, toPage: 2)
        let other = try #require(try await call(webView,
            "return __vrAnchor.current(p)", arguments: ["p": 5.0 / Double(count)]) as? [String: Any])
        #expect(other["page"] as? Int == 2)
        #expect(other["expectedPage"] as? Int == 5)
        #expect(try await call(webView, "return __vrAnchor.sticky === null") as? Bool == true)

        let same = try #require(try await call(webView,
            "return __vrAnchor.current(p)", arguments: ["p": 2.0 / Double(count)]) as? [String: Any])
        #expect(same["page"] as? Int == 2)
        #expect(same["expectedPage"] as? Int == 2)
        #expect(try await call(webView, "return __vrAnchor.sticky !== null") as? Bool == true)

        // Already held, so it was read on its page: a progression from before
        // a relayout does not end it.
        let held = try #require(try await call(webView,
            "return __vrAnchor.current(p)", arguments: ["p": 5.0 / Double(count)]) as? [String: Any])
        #expect(held["held"] as? Bool == true)
        #expect(held["expectedPage"] as? Int == 5)
        #expect(ContentAnchor(json: held["anchor"]) == ContentAnchor(json: same["anchor"]))
        #expect(try await call(webView, "return __vrAnchor.sticky !== null") as? Bool == true)
    }

    /// Task 0253: an instant turn moves one page, and none past either edge.
    @Test func turnMovesOnePageAndStopsAtTheChaptersEdges() async throws {
        let webView = try await load(paragraphs(120))
        let count = try #require(try await call(webView, "return Math.round(document.scrollingElement.scrollWidth / innerWidth)") as? Int)
        let page = "Math.round(scrollX / innerWidth)"
        #expect(try await call(webView, "return __vrAnchor.turn(-390)") as? Bool == false)
        #expect(try await call(webView, "return __vrAnchor.turn(390) && \(page)") as? Int == 1)
        #expect(try await call(webView, "return __vrAnchor.turn(-390) && \(page)") as? Int == 0)
        let last = try await call(webView, "let n = 0; while (n < 500 && __vrAnchor.turn(390)) n++; return [n, \(page)]") as? [Int]
        #expect(last == [count - 1, count - 1])
    }

    /// Task 0253: right to left, a turn to the left goes on.
    @Test func turnFollowsRightToLeftPages() async throws {
        let webView = try await load(paragraphs(120))
        _ = try await call(webView, "document.documentElement.style.direction = 'rtl'; return 1")
        try await waitForStableLayout(webView)
        _ = try await call(webView, "window.scrollTo(0, 0); return 1")
        #expect(try await call(webView, "return __vrAnchor.turn(390)") as? Bool == false)
        let x = try #require(try await call(webView,
            "return __vrAnchor.turn(-390) && __vrAnchor.turn(-390) && Math.round(scrollX / innerWidth)") as? Int)
        #expect(x == -2)
    }

    /// Task 0253: only a scroll soon after the turn is a revert. A later one, or
    /// one after a deliberate move (`unstick`), stays.
    @Test func onlyAScrollRightAfterATurnIsUndone() async throws {
        let webView = try await load(paragraphs(120))
        func pageAfter(_ before: String) async throws -> Int? {
            try await call(webView, """
                const real = performance.now;
                try {
                    __vrAnchor.unstick();
                    window.scrollTo({ left: 5 * innerWidth, behavior: "instant" });
                    __vrAnchor.turn(390);
                    \(before)
                    window.scrollTo({ left: 2 * innerWidth, behavior: "instant" });
                    window.dispatchEvent(new Event("scroll"));
                    return Math.round(scrollX / innerWidth);
                } finally { performance.now = real; }
                """) as? Int
        }
        #expect(try await pageAfter("") == 6)
        #expect(try await pageAfter("const at = real.call(performance) + 1500; performance.now = () => at;") == 2)
        #expect(try await pageAfter("__vrAnchor.unstick();") == 2)
    }

    /// Task 0253: a progression read on the page WebKit put back is stale once
    /// `current` has undone that; one read on the landed page is not.
    @Test func currentSaysWhetherItsRepairMadeTheProgressionStale() async throws {
        let webView = try await load(paragraphs(120))
        func moved(progressionOfPage page: Int) async throws -> [Int]? {
            try await call(webView, """
                __vrAnchor.unstick();
                window.scrollTo({ left: 5 * innerWidth, behavior: "instant" });
                __vrAnchor.turn(390);
                window.scrollTo({ left: 2 * innerWidth, behavior: "instant" });
                const c = __vrAnchor.current(\(page) * innerWidth / document.scrollingElement.scrollWidth);
                return [c.moved ? 1 : 0, c.page];
                """) as? [Int]
        }
        #expect(try await moved(progressionOfPage: 2) == [1, 6])
        #expect(try await moved(progressionOfPage: 6) == [0, 6])
    }

    /// Task 0253: a page change while text is selected is the reader's; it is
    /// not undone when the selection goes away either.
    @Test func aPageMovedWithASelectionIsKeptAfterIt() async throws {
        let webView = try await load(paragraphs(120))
        let page = try await call(webView, """
            window.scrollTo({ left: 5 * innerWidth, behavior: "instant" });
            __vrAnchor.turn(390);
            const selection = document.getSelection();
            selection.selectAllChildren(document.querySelector("p"));
            window.scrollTo({ left: 2 * innerWidth, behavior: "instant" });
            window.dispatchEvent(new Event("scroll"));
            selection.removeAllRanges();
            window.dispatchEvent(new Event("scroll"));
            return Math.round(scrollX / innerWidth);
            """) as? Int
        #expect(page == 2)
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

    /// Review 184 P1: the context bound counts UTF-16 units, as the script
    /// searches in them; one base letter with hundreds of combining marks is
    /// one grapheme but not a small context.
    @Test func contextIsBoundedInUTF16Units() {
        let stacked = "e" + String(repeating: "\u{301}", count: 300)
        #expect(stacked.count == 1)
        #expect(ContentAnchor(offset: 1, length: 3, prefix: stacked, suffix: "") == nil)
        #expect(ContentAnchor(offset: 1, length: 3, prefix: "", suffix: stacked) == nil)
        #expect(ContentAnchor(json: ["v": 1, "offset": 1, "length": 3, "prefix": "", "suffix": stacked]) == nil)
        #expect(ContentAnchor(offset: 1, length: 3, prefix: String(repeating: "😀", count: 33), suffix: "") == nil)
        #expect(ContentAnchor(offset: 1, length: 3, prefix: String(repeating: "😀", count: 32), suffix: "") != nil)
    }

    /// Text with combining marks and emoji: a captured anchor is within the
    /// Swift bounds, never splits a surrogate pair, and resolves exactly.
    @Test func combiningMarksAndEmojiRoundTrip() async throws {
        let body = (1...150).map { n in
            "<p>Cafe\u{301} 😀 n\u{303}o\u{308} \(n) a\u{301}\u{302}\u{303}\u{304}\u{305} 👩‍👩‍👧 o\u{308}\u{301} text.</p>"
        }.joined(separator: "\n")
        let webView = try await load(body)
        let count = try #require(try await call(webView,
            "return Math.round(document.scrollingElement.scrollWidth / innerWidth)") as? Int)
        #expect(count > 3)
        for page in [1, count / 2, count - 1] {
            try await scroll(webView, toPage: page)
            let fields = try #require(try await call(webView, "return __vrAnchor.capture()") as? [String: Any])
            let anchor = try #require(ContentAnchor(json: fields), "page \(page): \(fields)")
            for context in [anchor.prefix, anchor.suffix] {
                #expect(!context.unicodeScalars.contains { (0xD800...0xDFFF).contains($0.value) })
                #expect(!context.contains("\u{FFFD}"))
            }
            try await scroll(webView, toPage: 0)
            let resolved = try #require(try await call(webView,
                "return __vrAnchor.resolve(a)", arguments: ["a": anchor.json]) as? [String: Any])
            #expect(resolved["page"] as? Int == page)
            #expect(resolved["mode"] as? String == "exact")
        }
    }

    /// Review 184 P1: repairing an anchor in very repetitive text (every
    /// position matches the context) takes one search each way, not one per
    /// match.
    @Test func repairSearchIsBoundedOnRepetitiveText() async throws {
        let webView = try await load(paragraphs(4))
        _ = try await call(webView, """
            const d = document.createElement('div'); d.style.display = 'none';
            d.textContent = 'a'.repeat(4000000); document.body.prepend(d); return 1
            """)
        // (Builds the index, outside the timing.)
        let text = try #require(try await call(webView, "return __vrAnchor.text().length") as? Int)
        let a32 = String(repeating: "a", count: 32)
        let anchor = try #require(ContentAnchor(
            offset: 2_000_000, length: text, prefix: a32, suffix: String(repeating: "a", count: 31) + "X"))
        let result = try #require(try await call(webView, """
            const t = performance.now(); const r = __vrAnchor.resolve(a);
            return [performance.now() - t, r ? r.mode : null, r ? r.offset : null]
            """, arguments: ["a": anchor.json]) as? [Any])
        let ms = try #require(result[0] as? Double)
        #expect(result[1] as? String == "prefix", "\(result)")
        // The nearest match is the saved offset itself.
        #expect(result[2] as? Int == anchor.offset, "\(result)")
        // One match per position: a loop over the matches took ~200 ms here.
        #expect(ms < 120, "resolve took \(ms) ms")
    }

    /// Review 184 P2: text that draws nothing (a hidden section) is skipped
    /// when finding the first character on the page, not taken as "after it".
    @Test func hiddenTextIsSkippedWhenSaving() async throws {
        let visibleBefore = (1...8).map { "<p>Opening paragraph \($0) with a few words in it.</p>" }
        let hidden = (1...80).map { "<p>Hidden paragraph \($0) that is never drawn on any page.</p>" }
        let visibleAfter = (1...50).map { "<p>Visible paragraph \($0) says something about the quick fox.</p>" }
        let webView = try await load(visibleBefore.joined() + "<div style=\"display:none\">"
            + hidden.joined() + "</div>" + visibleAfter.joined())
        let text = try #require(try await call(webView, "return __vrAnchor.text()") as? String)
        let hiddenStart = try #require(text.range(of: "Hidden paragraph 1 ")).lowerBound.utf16Offset(in: text)
        let hiddenEnd = try #require(text.range(of: "Visible paragraph 1 ")).lowerBound.utf16Offset(in: text)
        // The binary search, as when the caret probe misses.
        _ = try await call(webView,
            "Object.defineProperty(document, 'caretRangeFromPoint', { value: () => null }); return 1")
        let searches = try #require(try await call(webView, "return __vrAnchor.stats().searches") as? Int)
        // The hidden section is the middle of the chapter's text, where the
        // search looks first.
        #expect(hiddenStart < text.utf16.count / 2 && text.utf16.count / 2 < hiddenEnd)
        let count = try #require(try await call(webView,
            "return Math.round(document.scrollingElement.scrollWidth / innerWidth)") as? Int)
        #expect(count >= 4)
        // (The last column holds only the body's bottom padding.)
        for page in 1...2 {
            try await scroll(webView, toPage: page)
            let anchor = try #require(ContentAnchor(json: try await call(webView, "return __vrAnchor.capture()")))
            #expect(!(hiddenStart..<hiddenEnd).contains(anchor.offset),
                    "page \(page): \(anchor.offset) is in the hidden section \(hiddenStart)..<\(hiddenEnd)")
            #expect(!anchor.suffix.hasPrefix("Hidden"), "page \(page): \(anchor.suffix)")
            let check = try #require(try await call(webView,
                "return __vrAnchor.check(a)", arguments: ["a": anchor.json]) as? [String: Any])
            #expect(check["visible"] as? Bool == true, "page \(page): \(check)")
        }
        #expect(try await call(webView, "return __vrAnchor.stats().searches") as? Int ?? 0 > searches)
    }

    /// Review 184 P2: dragging a selection handle to the page edge scrolls
    /// the page natively, with no drag of the scroll view: that move unsticks
    /// the anchor. A relayout during a selection still keeps the place.
    @Test func selectionAutoscrollUnsticks() async throws {
        let webView = try await load(paragraphs(120))
        try await scroll(webView, toPage: 3)
        _ = try await call(webView, "return __vrAnchor.current().anchor")
        _ = try await call(webView, """
            const r = document.createRange(); r.selectNodeContents(document.querySelectorAll('p')[20]);
            getSelection().removeAllRanges(); getSelection().addRange(r); return 1
            """)
        _ = try await call(webView, "document.documentElement.style.fontSize = '22px'; return 1")
        _ = try await call(webView, "await __vrAnchor.settle(); await __vrAnchor.settle(); return 1")
        #expect(try await call(webView, "return __vrAnchor.sticky !== null") as? Bool == true)
        let page = try #require(try await call(webView, "return Math.round(scrollX / innerWidth)") as? Int)
        try await scroll(webView, toPage: page + 1)
        let unstuck = try await waitUntil {
            try await self.call(webView, "return __vrAnchor.sticky === null") as? Bool == true
        }
        #expect(unstuck, "the anchor stayed sticky after the page moved")
    }

    /// Review 184 P2: the settle ends by its deadline, not up to a timer
    /// period after it (a web view off screen gets no frames).
    @Test func settleNeverPassesItsBudget() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let waiter = AnchorLoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiter.onFinish = { done.resume() }
            webView.loadHTMLString("<html><body><p>Off screen.</p></body></html>", baseURL: nil)
        }
        _ = try await webView.evaluateJavaScript(ContentAnchor.scriptSource + ";1")
        let ms = try #require(try await call(webView,
            """
            window.requestAnimationFrame = () => 0;
            const t = performance.now(); await __vrAnchor.settle(125); return performance.now() - t
            """) as? Double)
        // Three 50 ms waits would end at 150 ms or later.
        #expect(ms < 142, "settle(125) took \(ms) ms")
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
