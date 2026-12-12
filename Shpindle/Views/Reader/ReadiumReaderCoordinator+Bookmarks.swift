// Purpose: Task 0182 — which EPUB bookmarks are on the page on screen, found by
// their text in the live layout, so a bookmark keeps its page through a reflow
// (font size, rotation) and a pulled one is found too.
//
// Key decisions:
// - A bookmark saves the first words on its page (`firstVisibleText`'s
//   page-sourced quote, taken from one text node) and the text before them.
//   The script finds the quote in a text node; with several copies, the one
//   whose preceding text best matches the saved `before` wins, and among
//   equally good ones the copy nearest the saved progression (repetitive text:
//   refrains, the test fixtures' word cycles).
// - The jump (`navigateToBookmark`) goes to the saved progression, then asks
//   the script where the text is now and, when the reflow moved it to another
//   page, goes to that page. Readium's own text-quote jump takes the first of
//   equally good copies, so it is not used for bookmarks.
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
import ReadiumShared

extension ReadiumReaderCoordinator {
    /// One quoted bookmark for the page script.
    struct BookmarkQuote: Equatable, Sendable {
        let quote: String
        let before: String?
        /// The saved progression in the chapter: breaks ties between copies.
        var progression: Double? = nil
    }

    /// Where the script found a quote.
    struct BookmarkQuoteResult: Equatable, Sendable {
        let visibility: ReaderBookmarkVisibility.QuoteResult
        /// The progression of the page holding it (nil when not found).
        let pageProgression: Double?
    }

    /// The most characters of a quote the script searches for.
    nonisolated static let bookmarkQuoteLength = 120
    /// The most characters of preceding text compared.
    nonisolated static let bookmarkBeforeLength = 80

    /// One result per quote, in order; nil when the script could not run.
    func bookmarkQuotesOnPage(_ quotes: [BookmarkQuote]) async -> [ReaderBookmarkVisibility.QuoteResult]? {
        await locateBookmarkQuotes(quotes)?.map(\.visibility)
    }

    func locateBookmarkQuotes(_ quotes: [BookmarkQuote]) async -> [BookmarkQuoteResult]? {
        guard !quotes.isEmpty else { return [] }
        guard let navigator = boundNavigator,
              let script = Self.bookmarkProbeScript(quotes),
              case .success(let value)? = await evaluateWithoutNoting(script, in: navigator),
              let json = value as? String else { return nil }
        return Self.parseBookmarkProbe(json, count: quotes.count)
    }

    /// The Bookmarks tab's jump: the saved progression, then the page that
    /// holds the saved text if a reflow moved it. One Back entry (the first go).
    func navigateToBookmark(
        _ target: ReadiumShared.Locator, quote: BookmarkQuote, performance: ReaderPerformance? = nil
    ) {
        Task { [weak self] in
            guard let self else {
                performance?.finish(completed: false)
                return
            }
            _ = await correctBookmarkJump(target, quote: quote, performance: performance)
        }
    }

    /// `navigateToBookmark`, awaitable (tests). True when it ended on the text's page.
    @discardableResult
    func correctBookmarkJump(
        _ target: ReadiumShared.Locator, quote: BookmarkQuote, performance: ReaderPerformance? = nil
    ) async -> Bool {
        // Not animated: a smooth scroll still running would race the correction.
        guard await performNavigation(
            to: target, source: .bookmark, options: NavigatorGoOptions(animated: false),
            performance: performance),
              let navigator = boundNavigator else {
            AppLogger.epub.info("bookmark jump: the progression go did not complete")
            return false
        }
        let found = await locateBookmarkQuotes([quote])?.first
        AppLogger.epub.info("""
            bookmark jump: text \(String(describing: found?.visibility), privacy: .public) \
            page \(found?.pageProgression ?? -1, privacy: .public) \
            at \(navigator.currentLocation?.locations.progression ?? -1, privacy: .public)
            """)
        guard let found else { return false }
        guard found.visibility == .offPage, let progression = found.pageProgression,
              let href = navigator.currentLocation?.href else { return found.visibility == .onPage }
        let corrected = ReadiumShared.Locator(
            href: href, mediaType: .xhtml, locations: .init(progression: progression))
        let moved = await afterPageTurns { [weak self] in
            guard let self, boundNavigator === navigator, !Task.isCancelled else { return false }
            bumpBridgeGeneration()
            return await navigator.go(to: corrected, options: NavigatorGoOptions(animated: false))
        }
        AppLogger.epub.info("bookmark jump: corrected to \(progression, privacy: .public) moved \(moved, privacy: .public)")
        return moved
    }

    nonisolated static func bookmarkProbeScript(_ quotes: [BookmarkQuote]) -> String? {
        let payload = quotes.map { quote -> [String: Any] in
            var item: [String: Any] = ["q": String(quote.quote.prefix(bookmarkQuoteLength))]
            if let before = quote.before { item["b"] = String(before.suffix(bookmarkBeforeLength)) }
            if let progression = quote.progression, progression.isFinite { item["p"] = progression }
            return item
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let literal = String(data: data, encoding: .utf8) else { return nil }
        return "(\(bookmarkProbeFunction))(\(literal));"
    }

    /// `{v: "on" | "off" | "none", p: page progression}` per quote, as a JSON string.
    nonisolated static func parseBookmarkProbe(_ json: String, count: Int) -> [BookmarkQuoteResult]? {
        guard let data = json.data(using: .utf8),
              let values = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              values.count == count else { return nil }
        return values.map { value in
            let visibility: ReaderBookmarkVisibility.QuoteResult = switch value["v"] as? String {
            case "on": .onPage
            case "off": .offPage
            default: .notFound
            }
            let progression = (value["p"] as? NSNumber)?.doubleValue
            let valid = progression.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
            return BookmarkQuoteResult(visibility: visibility, pageProgression: valid)
        }
    }

    private nonisolated static let bookmarkProbeFunction = """
    function (items) {
      var w = window.innerWidth, h = window.innerHeight;
      var scroller = document.scrollingElement, total = scroller.scrollWidth;
      var rtl = getComputedStyle(document.body).direction === "rtl";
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
      function box(c) {
        range.setStart(c.node, c.offset);
        range.setEnd(c.node, c.offset + 1);
        var rects = range.getClientRects();
        return rects.length ? rects[0] : range.getBoundingClientRect();
      }
      // The progression of the start of the page holding the box (paginated, LTR).
      function pageProgression(b) {
        if (rtl || !(total > 0) || !(w > 0)) { return null; }
        var page = Math.floor((b.left + b.width / 2 + window.scrollX) / w);
        return Math.min(1, Math.max(0, page * w / total));
      }
      return JSON.stringify(items.map(function (item) {
        var quote = item.q, before = squash(item.b || ""), found = [], bestScore = -1;
        if (!quote || !/\\S/.test(quote)) { return { v: "none" }; }
        for (var i = 0; i < nodes.length; i++) {
          var data = nodes[i].data, at = data.indexOf(quote);
          while (at >= 0) {
            var score = before ? commonTail(preceding(i, at, before.length + 40), before) : 0;
            if (score > bestScore) { bestScore = score; found = []; }
            if (score === bestScore) { found.push({ node: nodes[i], offset: at }); }
            at = data.indexOf(quote, at + 1);
          }
        }
        if (!found.length) { return { v: "none" }; }
        var best = null;
        for (var k = 0; k < found.length; k++) {
          var b = box(found[k]), p = pageProgression(b);
          var distance = (typeof item.p === "number" && p !== null) ? Math.abs(p - item.p) : k;
          if (!best || distance < best.distance) { best = { box: b, progression: p, distance: distance }; }
        }
        var cx = best.box.left + best.box.width / 2, cy = best.box.top + best.box.height / 2;
        var on = cx >= 0 && cx < w && cy >= 0 && cy < h;
        return { v: on ? "on" : "off", p: best.progression };
      }));
    }
    """
}
#endif
