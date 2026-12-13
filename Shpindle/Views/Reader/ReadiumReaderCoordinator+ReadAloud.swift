// Purpose: Task 0126 — read aloud on the rendered page.
// - Where it starts: the first word on the page. Readium's
//   `firstVisibleElementLocator` gives the whole first visible block's text, so a
//   paragraph carried over from the previous page would be read from its
//   beginning. The words on the page are measured and the first in the page's
//   reading order (left-to-right, right-to-left, or vertical) wins. Readium's
//   block text is the fallback.
// - Where it follows: see ReadiumReaderCoordinator+ReadAloudFollow.swift (0133).
// - DEBUG: the render harness gets the words actually visible on the page, in
//   reading order, to check both independently of the code above.
//
// @coordinates-with: ReadiumEPUBHost+TTSFollow.swift, ReaderRenderRecorder.swift,
//   ReadiumReaderCoordinator+Script.swift (evaluate), TTSStartOffset.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import ReadiumShared

/// Text at the top of the page on screen.
struct ReadAloudVisibleText: Sendable, Equatable {
    enum Source: String, Sendable {
        /// The first word on the page, in its reading order.
        case page
        /// Readium's first visible block (may begin on the previous page).
        case element
    }

    let text: String
    let before: String?
    let source: Source
    /// Task 0187: the progression of the page the text was measured on, and one
    /// page's span of it, from the same script run (paginated LTR; nil otherwise).
    var pageProgression: Double? = nil
    var pageSpan: Double? = nil
    /// The path of the document the script ran in (task 0187): which chapter
    /// the text is from.
    var resource: String? = nil
}

extension ReadiumReaderCoordinator {
    /// Most characters of page text sent back. Only the first words are matched.
    nonisolated static let readAloudQuoteLength = 300

    /// The first text on the visible page, or nil when there is none to find.
    func firstVisibleText() async -> ReadAloudVisibleText? {
        let visible = await findFirstVisibleText()
        #if DEBUG
        // Task 0133: the page's first words next to the start text found.
        let pageWords = await visibleWordsForTests().prefix(8).joined(separator: " ")
        AppLogger.tts.info("""
            read aloud page: first words="\(pageWords, privacy: .public)" \
            start(\(visible?.source.rawValue ?? "none", privacy: .public))="\(String((visible?.text ?? "").prefix(60)), privacy: .public)"
            """)
        if ReaderRenderRecorder.isRecording {
            let words = await visibleWordsForTests()
            ReaderRenderRecorder.readAloudCheck(
                "anchor", source: visible?.source.rawValue ?? "none",
                passed: visible.map { ReadAloudPageCheck.startsWith(words, $0.text) } ?? false,
                detail: "page: \(words.prefix(6).joined(separator: " ")) | start: \(visible.map { String($0.text.prefix(40)) } ?? "")")
        }
        #endif
        return visible
    }

    /// The first text on the visible page, without the DEBUG checks (task 0182: bookmarks).
    func findFirstVisibleText() async -> ReadAloudVisibleText? {
        guard let navigator = boundNavigator else { return nil }
        if case .success(let value) = await evaluate(Self.firstVisibleTextScript, in: navigator),
           let json = value as? String,
           let visible = Self.parseFirstVisibleText(json) {
            return visible
        }
        guard let text = await navigator.firstVisibleElementLocator()?.text.highlight,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ReadAloudVisibleText(
            text: String(text.prefix(Self.readAloudQuoteLength)), before: nil, source: .element)
    }

    /// Decodes the script's JSON reply; nil for a missing or empty text.
    nonisolated static func parseFirstVisibleText(_ json: String) -> ReadAloudVisibleText? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let before = (object["before"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ReadAloudVisibleText(
            text: String(text.prefix(readAloudQuoteLength)),
            before: before.map { String($0.suffix(200)) },
            source: .page,
            pageProgression: (object["p"] as? NSNumber).flatMap { $0.doubleValue.isFinite ? $0.doubleValue : nil },
            pageSpan: (object["s"] as? NSNumber).flatMap { $0.doubleValue.isFinite && $0.doubleValue > 0 ? $0.doubleValue : nil },
            resource: (object["u"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The first word on the page in its reading order: among the words of the
    /// text nodes that intersect the viewport, those whose centre is on the page,
    /// the first line (top-down; for vertical writing the first column, from the
    /// right for vertical-rl), then the first word on it (left-to-right, or
    /// right-to-left for rtl). Returns `{text, before}` from that word as a JSON
    /// string (or null). The quote comes from that text node only: joining nodes
    /// could glue or split words differently from the text read aloud.
    /// (A caret hit-test in the margin is not reliable: with bidi text WebKit
    /// returned the second line's start.)
    static let firstVisibleTextScript = """
    (function () {
      var w = window.innerWidth, h = window.innerHeight;
      var style = getComputedStyle(document.body);
      var mode = style.writingMode || style.webkitWritingMode || "horizontal-tb";
      var vertical = mode.indexOf("vertical") === 0 || mode.indexOf("tb") === 0;
      var rtl = style.direction === "rtl";
      var columnsFromRight = vertical && mode.indexOf("lr") < 0;
      function intersects(b) { return b.right > 0 && b.left < w && b.bottom > 0 && b.top < h; }
      // Line position, then position along the line, in reading order.
      function keys(b) {
        if (vertical) { return [columnsFromRight ? -b.right : b.left, b.top, b.width]; }
        return [b.top, rtl ? -b.right : b.left, b.height];
      }
      var best = null, r = document.createRange(), re = /\\S+/g, n, m;
      var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while ((n = walker.nextNode())) {
        if (!/\\S/.test(n.data)) { continue; }
        r.selectNodeContents(n);
        if (!intersects(r.getBoundingClientRect())) { continue; }
        re.lastIndex = 0;
        while ((m = re.exec(n.data))) {
          r.setStart(n, m.index); r.setEnd(n, m.index + m[0].length);
          var b = r.getBoundingClientRect();
          var cx = b.left + b.width / 2, cy = b.top + b.height / 2;
          if (b.width <= 0 || cx < 0 || cx >= w || cy < 0 || cy >= h) { continue; }
          var k = keys(b);
          if (!best) { best = { node: n, offset: m.index, k: k, b: b }; continue; }
          var sameLine = Math.abs(k[0] - best.k[0]) <= Math.min(k[2], best.k[2]) / 2;
          if ((!sameLine && k[0] < best.k[0]) || (sameLine && k[1] < best.k[1])) {
            best = { node: n, offset: m.index, k: k, b: b };
          }
        }
      }
      if (!best) { return null; }
      var node = best.node, offset = best.offset;
      var before = node.data.slice(0, offset);
      walker.currentNode = node;
      var prev;
      while (before.length < 200 && (prev = walker.previousNode())) { before = prev.data + " " + before; }
      // Task 0187: the page this word is on, measured in the same run (paginated, LTR).
      var scroller = document.scrollingElement, total = scroller ? scroller.scrollWidth : 0, p = null, s = null;
      if (!rtl && !vertical && total > 0 && w > 0) {
        p = Math.min(1, Math.max(0, Math.floor((best.b.left + best.b.width / 2 + window.scrollX) / w) * w / total));
        s = w / total;
      }
      return JSON.stringify({ text: node.data.slice(offset, offset + 600), before: before.slice(-200), p: p, s: s, u: window.location.pathname });
    })();
    """
}

#if DEBUG
/// DEBUG checks of read aloud against the words visible on the page.
enum ReadAloudPageCheck {
    /// Words compared: enough to include a fixture line's unique number (each
    /// line repeats "The keeper counts tide").
    static let wordCount = 6

    /// Whether the page's first words (reading order) are the quote's first words.
    static func startsWith(_ visible: [String], _ quote: String) -> Bool {
        let wanted = Array(words(quote).prefix(wordCount))
        return !wanted.isEmpty && Array(visible.prefix(wanted.count)) == wanted
    }

    /// Whether the quote's first words appear in a row among the visible words.
    static func contains(_ visible: [String], _ quote: String) -> Bool {
        let wanted = Array(words(quote).prefix(wordCount))
        guard !wanted.isEmpty, visible.count >= wanted.count else { return false }
        return (0...(visible.count - wanted.count)).contains { Array(visible[$0..<$0 + wanted.count]) == wanted }
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }
}

extension ReadiumReaderCoordinator {
    /// The words whose centre is inside the viewport, in reading order: lines
    /// top-down, each left-to-right (right-to-left for rtl).
    static let visibleWordsScript = """
    (function () {
      var w = window.innerWidth, h = window.innerHeight;
      var rtl = getComputedStyle(document.body).direction === "rtl";
      var words = [], r = document.createRange(), re = /\\S+/g, n, m;
      var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while ((n = walker.nextNode())) {
        re.lastIndex = 0;
        while ((m = re.exec(n.data))) {
          r.setStart(n, m.index); r.setEnd(n, m.index + m[0].length);
          var b = r.getBoundingClientRect();
          var cx = b.left + b.width / 2, cy = b.top + b.height / 2;
          if (b.width > 0 && cx >= 0 && cx < w && cy >= 0 && cy < h) {
            words.push([b.top, b.left, b.right, b.height, m[0]]);
          }
        }
      }
      words.sort(function (a, b) {
        if (Math.abs(a[0] - b[0]) > Math.min(a[3], b[3]) / 2) { return a[0] - b[0]; }
        return rtl ? b[2] - a[2] : a[1] - b[1];
      });
      return JSON.stringify(words.map(function (x) { return x[4]; }));
    })();
    """

    func visibleWordsForTests() async -> [String] {
        guard let navigator = boundNavigator,
              case .success(let value) = await evaluate(Self.visibleWordsScript, in: navigator, limit: 5_000_000_000),
              let json = value as? String, let data = json.data(using: .utf8),
              let words = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return words
    }

    /// Whether `quote` shows on the page once the navigation has finished
    /// drawing: the page's words must be unchanged over three looks 100 ms apart
    /// (the page turn is animated), for up to 5 s. DEBUG harness instrumentation.
    func waitUntilVisibleForTests(_ quote: String) async -> Bool {
        var last: [String] = []
        var unchanged = 0
        for _ in 0..<50 {
            let words = await visibleWordsForTests()
            unchanged = words == last ? unchanged + 1 : 0
            last = words
            if unchanged >= 2 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return ReadAloudPageCheck.contains(last, quote)
    }
}
#endif
#endif
