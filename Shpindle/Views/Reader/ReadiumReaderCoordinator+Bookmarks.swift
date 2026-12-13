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

    /// A probe script and how many quotes it answers for. Built off the main
    /// actor (`bookmarkPagePlan`); only running it touches WebKit.
    struct BookmarkProbe: Equatable, Sendable {
        let script: String
        let count: Int

        nonisolated init?(_ quotes: [BookmarkQuote]) {
            guard !quotes.isEmpty, let script = ReadiumReaderCoordinator.bookmarkProbeScript(quotes) else {
                return nil
            }
            self.script = script
            count = quotes.count
        }
    }

    /// What deciding "which bookmarks are on the page" needs, worked out off
    /// the main actor: the bookmarks in each visible resource, and the probe
    /// for the quoted ones in the resource the page script runs in.
    struct BookmarkPagePlan: Sendable {
        struct Candidate: Sendable, Equatable {
            let id: UUID
            let href: String
            let progression: Double?
            /// Index into the probe's results; nil when not probed.
            let quoteIndex: Int?
        }

        /// Fixed layout: a bookmark in a visible resource is on the page.
        var wholePage: Set<UUID> = []
        var candidates: [Candidate] = []
        var probe: BookmarkProbe?
    }

    /// `async` and nonisolated, so the filtering, href resolving and script
    /// encoding run off the main actor (they grow with the book's bookmarks).
    nonisolated static func bookmarkPagePlan(
        _ bookmarks: [BookmarkRecord], visibleHrefs: [String], probedHref: String?,
        readingOrder: [String], fixedLayout: Bool
    ) async -> BookmarkPagePlan {
        var plan = BookmarkPagePlan()
        var quotes: [BookmarkQuote] = []
        for href in Set(visibleHrefs).sorted() {
            let inResource = ReaderBookmarkVisibility.inChapter(
                bookmarks, currentHref: href, readingOrder: readingOrder)
            if fixedLayout {
                plan.wholePage.formUnion(inResource.map(\.bookmarkId))
                continue
            }
            for record in inResource {
                var index: Int?
                if href == probedHref, let quote = record.locator.textQuote, !quote.isEmpty {
                    index = quotes.count
                    quotes.append(BookmarkQuote(
                        quote: quote, before: record.locator.textContextBefore,
                        progression: record.locator.progression))
                }
                plan.candidates.append(.init(
                    id: record.bookmarkId, href: href, progression: record.locator.progression, quoteIndex: index))
            }
        }
        plan.probe = BookmarkProbe(quotes)
        return plan
    }

    /// Folds the probe's answers into the ids on the page; off the main actor
    /// (it grows with the book's bookmarks).
    nonisolated static func bookmarkVisibleIds(
        plan: BookmarkPagePlan, results: [ReaderBookmarkVisibility.QuoteResult],
        visible: [String: ClosedRange<Double>]
    ) async -> Set<UUID> {
        var ids = plan.wholePage
        for candidate in plan.candidates {
            let quote = candidate.quoteIndex.flatMap { $0 < results.count ? results[$0] : nil }
            if ReaderBookmarkVisibility.isOnPage(
                quote: quote, progression: candidate.progression, visible: visible[candidate.href]) {
                ids.insert(candidate.id)
            }
        }
        return ids
    }

    /// How a text sample relates to the location it would be saved with.
    enum TextPairing: Equatable {
        /// Measured on the location's resource and page.
        case fresh
        /// From another chapter or page than the location: sample again.
        case stale
        /// Not measurable (RTL, vertical, Readium's fallback text): nothing
        /// proves the location is current, so no text is attached.
        case unverified
    }

    /// Whether the text sample was measured on the page `location` reports.
    nonisolated static func textPairing(_ text: ReadAloudVisibleText?, with location: ReadiumShared.Locator) -> TextPairing {
        guard let text else { return .fresh }
        if let resource = text.resource, !sameResource(servedPath(resource), location.href.string) { return .stale }
        guard text.resource != nil, let page = text.pageProgression, let span = text.pageSpan,
              let progression = location.locations.progression else { return .unverified }
        return abs(page - progression) < span / 2 ? .fresh : .stale
    }

    /// The most characters of a quote the script searches for.
    nonisolated static let bookmarkQuoteLength = 120
    /// The most characters of preceding text compared.
    nonisolated static let bookmarkBeforeLength = 80

    /// One result per quote, in order; nil when the script could not run.
    func bookmarkQuotesOnPage(_ probe: BookmarkProbe) async -> [ReaderBookmarkVisibility.QuoteResult]? {
        await runBookmarkProbe(probe)?.map(\.visibility)
    }

    /// `bookmarkQuotesOnPage` from quotes (tests and the jump's single quote).
    func bookmarkQuotesOnPage(_ quotes: [BookmarkQuote]) async -> [ReaderBookmarkVisibility.QuoteResult]? {
        await locateBookmarkQuotes(quotes)?.map(\.visibility)
    }

    func locateBookmarkQuotes(_ quotes: [BookmarkQuote]) async -> [BookmarkQuoteResult]? {
        guard !quotes.isEmpty else { return [] }
        guard let probe = BookmarkProbe(quotes) else { return nil }
        return await runBookmarkProbe(probe)
    }

    private func runBookmarkProbe(_ probe: BookmarkProbe) async -> [BookmarkQuoteResult]? {
        guard let navigator = boundNavigator,
              case .success(let value)? = await evaluateWithoutNoting(probe.script, in: navigator),
              let json = value as? String else { return nil }
        let count = probe.count
        // Decoding grows with the bookmarks: off the main actor.
        return await Task.detached(priority: .userInitiated) {
            Self.parseBookmarkProbe(json, count: count)
        }.value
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
        // Any turn requested from here on (during the go, the wait for the
        // destination, the text search) rejects the correction.
        let turnSerial = pageTurns?.requestSerial
        // Not animated: a smooth scroll still running would race the correction.
        guard await performNavigation(
            to: target, source: .bookmark, options: NavigatorGoOptions(animated: false),
            performance: performance),
              let navigator = boundNavigator else {
            AppLogger.epub.info("bookmark jump: the progression go did not complete")
            return false
        }
        // Readium reports the destination a little after `go` returns (and
        // `currentLocation` follows): wait for the page that holds the target
        // before taking it as where the jump landed.
        let normalized = navigator.publication.normalizeLocator(target)
        await awaitBookmarkDestination(normalized, in: navigator)
        // The correction belongs to this jump: the resource and page it landed
        // on. Any later turn or jump moves the location, and the correction is
        // dropped. (Not the bridge generation: a line-fit relayout after a
        // chapter load bumps it, and that is when a correction is needed.)
        let landed = navigator.currentLocation
        if let pageTurns, let turnSerial, pageTurns.requestSerial != turnSerial {
            AppLogger.epub.info("bookmark jump: turns requested during the jump; no correction")
            return false
        }
        let stillHere: @MainActor () -> Bool = { [weak self] in
            guard let self, boundNavigator === navigator, !Task.isCancelled, let landed,
                  let now = navigator.currentLocation else { return false }
            return Self.sameBookmarkPage(landed, now)
        }
        guard let landed, Self.sameResource(normalized.href.string, landed.href.string) else {
            AppLogger.epub.info("bookmark jump: landed off the bookmark's resource; no correction")
            return false
        }
        let found = await locateBookmarkQuotes([quote])?.first
        guard stillHere() else {
            AppLogger.epub.info("bookmark jump: moved on before the correction; dropped")
            return false
        }
        AppLogger.epub.info("""
            bookmark jump: text \(String(describing: found?.visibility), privacy: .public) \
            page \(found?.pageProgression ?? -1, privacy: .public) \
            at \(navigator.currentLocation?.locations.progression ?? -1, privacy: .public)
            """)
        guard let found else { return false }
        guard found.visibility == .offPage, let progression = found.pageProgression else {
            return found.visibility == .onPage
        }
        let corrected = ReadiumShared.Locator(
            href: landed.href, mediaType: .xhtml, locations: .init(progression: progression))
        let correct: @MainActor () async -> Bool = { [weak self] in
            guard let self, stillHere() else { return false }
            bumpBridgeGeneration()
            return await navigator.go(to: corrected, options: NavigatorGoOptions(animated: false))
        }
        // Turns the reader queued while the text was being found would be
        // voided by entering the queue: the correction is dropped instead.
        let moved: Bool
        if let pageTurns, let turnSerial {
            guard stillHere(), pageTurns.requestSerial == turnSerial,
                  let result = await pageTurns.jump(unlessTurnedSince: turnSerial, correct) else {
                AppLogger.epub.info("bookmark jump: turns requested before the correction; dropped")
                return false
            }
            moved = result
        } else {
            moved = await afterPageTurns(correct)
        }
        AppLogger.epub.info("bookmark jump: corrected to \(progression, privacy: .public) moved \(moved, privacy: .public)")
        return moved
    }

    /// True once the navigator shows the page that holds `target` (the one
    /// resource, and its visible progression range containing the target's).
    nonisolated static func bookmarkDestinationReached(
        _ target: ReadiumShared.Locator, location: ReadiumShared.Locator?,
        visible: [String: ClosedRange<Double>]?
    ) -> Bool {
        guard let location, sameResource(target.href.string, location.href.string) else { return false }
        guard let progression = target.locations.progression,
              let range = visible?.first(where: { sameResource($0.key, target.href.string) })?.value else {
            return true
        }
        // Half open, like `ReaderBookmarkVisibility.isOnPage`: the first line
        // of the next page is not on this one.
        func inPage(_ value: Double) -> Bool {
            let epsilon = 0.0005
            if range.upperBound >= 1 - epsilon { return value >= range.lowerBound - epsilon }
            return value >= range.lowerBound - epsilon && value < range.upperBound - epsilon
        }
        guard inPage(progression) else { return false }
        return location.locations.progression.map(inPage) ?? true
    }

    /// Waits (bounded) for `bookmarkDestinationReached`; a jump that never
    /// gets there (clamped, refused) falls through after the timeout.
    private func awaitBookmarkDestination(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async {
        for _ in 0..<50 {
            let visible = navigator.viewport.map { viewport in
                Dictionary(viewport.resources.map { ($0.href.string, $0.progression) },
                           uniquingKeysWith: { first, _ in first })
            }
            if Self.bookmarkDestinationReached(target, location: navigator.currentLocation, visible: visible)
                || Task.isCancelled || boundNavigator !== navigator { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// The same page: resource, progression in it, and whole-book progression.
    nonisolated static func sameBookmarkPage(_ a: ReadiumShared.Locator, _ b: ReadiumShared.Locator) -> Bool {
        a.href.string == b.href.string
            && a.locations.progression == b.locations.progression
            && a.locations.totalProgression == b.locations.totalProgression
    }

    /// Two publication-relative hrefs name the same resource (one may carry a
    /// fragment or query, a leading slash, or percent-encoding). Not a suffix
    /// match: `Part/ch1.xhtml` and `ch1.xhtml` are different files.
    nonisolated static func sameResource(_ a: String, _ b: String) -> Bool {
        canonicalHref(a) == canonicalHref(b)
    }

    nonisolated static func canonicalHref(_ href: String) -> String {
        var path = href
        if let cut = path.firstIndex(where: { $0 == "#" || $0 == "?" }) { path = String(path[..<cut]) }
        path = path.removingPercentEncoding ?? path
        while path.hasPrefix("/") { path.removeFirst() }
        return path
    }

    /// The publication-relative href for a page's `location.pathname`, which
    /// is `/<serving base>/<href>` (Readium serves a publication under one
    /// random path component). Strips only that base.
    nonisolated static func servedPath(_ pathname: String) -> String {
        guard pathname.hasPrefix("/") else { return pathname }
        let rest = pathname.dropFirst()
        guard let slash = rest.firstIndex(of: "/") else { return "" }
        return String(rest[rest.index(after: slash)...])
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
