// Purpose: Task 0182 — which EPUB bookmarks are on the page on screen, found by
// their text in the live layout, so a bookmark keeps its page through a reflow
// (font size, rotation) and a pulled one is found too.
//
// Key decisions:
// - A bookmark saves the first words on its page (`firstVisibleText`'s
//   page-sourced quote, taken from one text node) and the text before them.
//   The script finds the quote in a text node; with several copies, the one
//   whose preceding text best matches the saved `before` wins.
// - "On the page" is the same test the first-visible-text script uses: the
//   quote's first character's box centre is inside the viewport.
// - Not found (an edited book, a quote cut by sync) reports `notFound`; the
//   caller then compares progressions instead.
// - Runs with `evaluateWithoutNoting`: an observer, it must not count towards
//   the restore's unanswered-script fallback.
//
// @coordinates-with: ReaderBookmarkController.swift (ReaderBookmarkVisibility),
//   ReadiumEPUBHost+Bookmarks.swift, ReadiumReaderCoordinator+ReadAloud.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator

extension ReadiumReaderCoordinator {
    /// One quoted bookmark for the page script.
    struct BookmarkQuote: Equatable, Sendable {
        let quote: String
        let before: String?
    }

    /// The most characters of a quote the script searches for.
    nonisolated static let bookmarkQuoteLength = 120
    /// The most characters of preceding text compared.
    nonisolated static let bookmarkBeforeLength = 80

    /// One result per quote, in order; nil when the script could not run.
    func bookmarkQuotesOnPage(_ quotes: [BookmarkQuote]) async -> [ReaderBookmarkVisibility.QuoteResult]? {
        guard !quotes.isEmpty else { return [] }
        guard let navigator = boundNavigator,
              let script = Self.bookmarkProbeScript(quotes),
              case .success(let value)? = await evaluateWithoutNoting(script, in: navigator),
              let json = value as? String else { return nil }
        return Self.parseBookmarkProbe(json, count: quotes.count)
    }

    nonisolated static func bookmarkProbeScript(_ quotes: [BookmarkQuote]) -> String? {
        let payload = quotes.map { quote -> [String: String] in
            var item = ["q": String(quote.quote.prefix(bookmarkQuoteLength))]
            if let before = quote.before { item["b"] = String(before.suffix(bookmarkBeforeLength)) }
            return item
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let literal = String(data: data, encoding: .utf8) else { return nil }
        return "(\(bookmarkProbeFunction))(\(literal));"
    }

    /// "on" / "off" / "none" per quote, as a JSON string.
    nonisolated static func parseBookmarkProbe(
        _ json: String, count: Int
    ) -> [ReaderBookmarkVisibility.QuoteResult]? {
        guard let data = json.data(using: .utf8),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String],
              values.count == count else { return nil }
        return values.map {
            switch $0 {
            case "on": .onPage
            case "off": .offPage
            default: .notFound
            }
        }
    }

    private nonisolated static let bookmarkProbeFunction = """
    function (items) {
      var w = window.innerWidth, h = window.innerHeight;
      function squash(s) { return s.replace(/\\s+/g, " ").trim(); }
      function commonTail(a, b) {
        var n = 0;
        while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) { n++; }
        return n;
      }
      var nodes = [], walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), n;
      while ((n = walker.nextNode())) { nodes.push(n); }
      function preceding(index, offset, length) {
        var text = nodes[index].data.slice(0, offset);
        for (var i = index - 1; i >= 0 && text.length < length; i--) { text = nodes[i].data + " " + text; }
        return squash(text);
      }
      var range = document.createRange();
      return JSON.stringify(items.map(function (item) {
        var quote = item.q, before = squash(item.b || ""), best = null;
        if (!quote || !/\\S/.test(quote)) { return "none"; }
        for (var i = 0; i < nodes.length; i++) {
          var data = nodes[i].data, at = data.indexOf(quote);
          while (at >= 0) {
            var score = before ? commonTail(preceding(i, at, before.length + 40), before) : 0;
            if (!best || score > best.score) { best = { node: nodes[i], offset: at, score: score }; }
            at = data.indexOf(quote, at + 1);
          }
        }
        if (!best) { return "none"; }
        range.setStart(best.node, best.offset);
        range.setEnd(best.node, best.offset + 1);
        var rects = range.getClientRects(), box = rects.length ? rects[0] : range.getBoundingClientRect();
        var cx = box.left + box.width / 2, cy = box.top + box.height / 2;
        return (cx >= 0 && cx < w && cy >= 0 && cy < h) ? "on" : "off";
      }));
    }
    """
}
#endif
