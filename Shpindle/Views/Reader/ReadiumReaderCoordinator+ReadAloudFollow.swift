// Purpose: Task 0133 — read aloud's follow-along on the rendered page.
// - Place the spoken sentence in the chapter on screen (`TTSFollowSpan`): where
//   its spoken word is relative to the page (on it, a page or more ahead, or
//   behind), and the exact page text and element for a Readium locator.
// - Underline that sentence with a Readium decoration (group `readAloud`). Not a
//   stored highlight; cleared on Stop.
// - Turn the page forward when the spoken word has left it. A plain
//   `goForward`, not a locator: the page on screen is already right while the
//   words are on it, and quote locators can land on a repeated passage.
//
// @coordinates-with: ReadiumEPUBHost+TTSFollow.swift, TTSFollowSpan.swift,
//   ReadiumReaderCoordinator+ReadAloud.swift, ReaderRenderRecorder.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit

/// Where the spoken word is, as seen from the page on screen.
struct ReadAloudPlacement: Sendable, Equatable, Decodable {
    enum Position: String, Sendable, Decodable {
        case visible, after, before, unknown
    }

    /// Exact page text around a range, and the element holding it.
    struct Quote: Sendable, Equatable, Decodable {
        let selector: String
        let highlight: String
        let before: String
        let after: String
        /// False when no context up to the cap made the quote occur once in its
        /// element: Readium could place it on another copy, so it is not used.
        var unique: Bool? = nil

        var isUsable: Bool { unique != false }
    }

    let position: Position
    /// For `after`: pages ahead of this one (1 = the next page).
    let pages: Int
    /// The page on screen is the chapter's last.
    let atEnd: Bool
    let sentence: Quote?
    let word: Quote?
    /// The spoken word is on this page but under the read-aloud bar.
    var covered: Bool? = nil

    static func parse(_ json: String) -> ReadAloudPlacement? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ReadAloudPlacement.self, from: data)
    }
}

/// What the follow-along does for one spoken position. Pure.
enum ReadAloudFollowStep: Equatable {
    case stay
    /// Turn one page forward.
    case turnForward
    /// Go to the spoken text (it is more than a page ahead, or in a later
    /// chapter that doesn't start on the next page).
    case jump

    /// `spoken` / `shown`: indexes in the publication's full reading order
    /// (image-only items included) of the spoken chapter and of the chapter on
    /// screen. `adjacent`: no chapter with text lies between them (nil: they are
    /// neighbours). `placement` is from the page on screen. Never moves back.
    /// A chapter on screen that can't be placed (review r3) is caught up from.
    static func decide(
        spoken: Int?, shown: Int?, adjacent: Bool? = nil, placement: ReadAloudPlacement?
    ) -> ReadAloudFollowStep {
        guard let spoken else { return .stay }
        guard let shown else { return .jump }
        guard spoken >= shown else { return .stay }
        if spoken > shown {
            let next = adjacent ?? (spoken == shown + 1)
            return next && placement?.atEnd == true ? .turnForward : .jump
        }
        guard let placement, placement.position == .after else { return .stay }
        // Review r2: a word locator that may sit on another copy is never
        // jumped to; one page forward at a time is always safe.
        return placement.pages <= 1 || placement.word?.isUsable != true ? .turnForward : .jump
    }
}

extension ReadiumReaderCoordinator {
    nonisolated static let readAloudDecorationGroup = "readAloud"

    /// Places `span` on the page on screen; with no span, only `atEnd` is known.
    /// `barTop`: the top of the read-aloud bar in window points, if it is up.
    func placeSpoken(_ span: TTSFollowSpan?, barTop: CGFloat?) async -> ReadAloudPlacement? {
        guard let navigator = boundNavigator else { return nil }
        let rtl = navigator.presentation.readingProgression == .rtl
        let spanJSON = span.flatMap { try? JSONEncoder().encode($0) }
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
        let page: UIView? = Self.pageWebView(in: navigator.view) ?? navigator.view
        let covered = page.map {
            Self.coveredFraction(pageFrame: $0.convert($0.bounds, to: nil), barTop: barTop)
        } ?? 0
        let script = "(\(Self.readAloudLocateScript))({\"span\": \(spanJSON), \"rtl\": \(rtl), \"covered\": \(covered)})"
        guard case .success(let value) = await evaluate(script, in: navigator),
              let json = value as? String else { return nil }
        return ReadAloudPlacement.parse(json)
    }

    /// Share (0...1) of the page's height hidden under the bar at `barTop`.
    nonisolated static func coveredFraction(pageFrame: CGRect, barTop: CGFloat?) -> Double {
        guard let barTop, barTop.isFinite, pageFrame.height > 0 else { return 0 }
        let hidden = min(max(0, pageFrame.maxY - barTop), pageFrame.height)
        return Double(hidden / pageFrame.height)
    }

    /// Underlines `quote` in the chapter `href`, or clears the underline.
    func underlineSpoken(_ quote: ReadAloudPlacement.Quote?, href: ReadiumShared.Locator?) {
        guard let navigator = boundNavigator else { return }
        var decorations: [Decoration] = []
        if let quote, let href {
            decorations = [Decoration(
                id: "readAloud", locator: Self.readAloudLocator(quote, in: href),
                style: .underline(tint: Self.readAloudUnderlineTint, isActive: false))]
        }
        navigator.apply(decorations: decorations, in: Self.readAloudDecorationGroup)
        #if DEBUG
        if ReaderRenderRecorder.isRecording {
            Task { [weak self] in
                guard let self else { return }
                let wanted = !decorations.isEmpty
                let drawnAsWanted = await waitForUnderlineForTests(visible: wanted)
                ReaderRenderRecorder.readAloudCheck(
                    wanted ? "underline" : "stopped", source: "decoration", passed: drawnAsWanted,
                    detail: quote.map { String($0.highlight.prefix(40)) } ?? "")
            }
        }
        #endif
    }

    /// A locator for `quote` in the chapter of `chapter`: the element first,
    /// then the exact page text inside it.
    nonisolated static func readAloudLocator(
        _ quote: ReadAloudPlacement.Quote, in chapter: ReadiumShared.Locator
    ) -> ReadiumShared.Locator {
        chapter.copy(
            locations: { $0 = .init(otherLocations: ["cssSelector": .string(quote.selector)]) },
            text: { $0 = .init(after: quote.after, before: quote.before, highlight: quote.highlight) })
    }

    /// Turns one page forward for read aloud. Not a user turn: no reading-speed
    /// sample. False when the reader is busy or at the end, or when `isCurrent`
    /// says the step is stale (stopped, restarted, or the page moved).
    func turnForwardForReadAloud(isCurrent: @MainActor () -> Bool) async -> Bool {
        guard let navigator = boundNavigator, navCommander?.linkHistory.isNavigating != true,
              restoreTarget == nil, isCurrent() else { return false }
        pageTurns?.noteExternalNavigation()
        PositionTrace.noteIntent(.programmatic("readAloud"))
        let turned = await navigator.goForward(options: NavigatorGoOptions(animated: true))
        if turned { await probeDisplayedPageAfterTurn() }
        return turned
    }

    /// Goes to `locator` for read aloud (a catch-up), falling back to `fallback`.
    /// A jump can wait behind other moves: `isCurrent` is asked again right
    /// before Readium moves, so a stale catch-up never runs.
    func jumpForReadAloud(
        to locator: ReadiumShared.Locator?, fallback: ReadiumShared.Locator?,
        isCurrent: @escaping @MainActor () -> Bool
    ) async -> Bool {
        guard isCurrent() else { return false }
        if let locator, await performNavigation(to: locator, source: .readAloud, shouldGo: isCurrent) { return true }
        guard isCurrent(), let fallback else { return false }
        return await performNavigation(to: fallback, source: .readAloud, shouldGo: isCurrent)
    }

    /// Soft blue: legible on light, sepia and dark pages.
    nonisolated static let readAloudUnderlineTint = UIColor(red: 0.2, green: 0.45, blue: 0.95, alpha: 1)

    /// Finds the spoken sentence in this chapter's text with whitespace removed
    /// (the same whitespace list as `TTSFollowWhitespace`). The n-th occurrence
    /// of its start when the counts agree, else the one nearest its share of
    /// the chapter; failing that, the spoken word alone. The word's first
    /// character decides the position: on the page, `pages` ahead in reading
    /// direction, or behind. Called as a function with `{span, rtl}`.
    static let readAloudLocateScript = """
    function (a) {
      function space(c) {
        return (c >= 9 && c <= 13) || c === 32 || c === 0x85 || c === 0xA0 || c === 0x1680
          || (c >= 0x2000 && c <= 0x200B) || c === 0x2028 || c === 0x2029 || c === 0x202F
          || c === 0x205F || c === 0x3000 || c === 0xFEFF;
      }
      var idx = window.__shpindleReadAloud;
      if (!idx || idx.body !== document.body) {
        var chars = [], nodes = [], offs = [], n;
        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode: function (t) {
            for (var p = t.parentNode; p && p !== document.body; p = p.parentNode) {
              if (p.nodeName === "SCRIPT" || p.nodeName === "STYLE" || (p.dataset && p.dataset.group)) {
                return NodeFilter.FILTER_REJECT;
              }
            }
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        while ((n = walker.nextNode())) {
          for (var i = 0; i < n.data.length; i++) {
            if (!space(n.data.charCodeAt(i))) { chars.push(n.data[i]); nodes.push(n); offs.push(i); }
          }
        }
        idx = window.__shpindleReadAloud = { body: document.body, text: chars.join(""), nodes: nodes, offs: offs };
      }
      var w = window.innerWidth, h = window.innerHeight, se = document.scrollingElement;
      var out = { position: "unknown", pages: 0,
        atEnd: se.scrollWidth - Math.abs(window.scrollX) - w < 1, sentence: null, word: null };
      var s = a.span, size = idx.text.length;
      if (!s || !size) { return JSON.stringify(out); }
      function all(q) {
        var r = [], i = q ? idx.text.indexOf(q) : -1;
        while (i >= 0 && r.length < 2000) { r.push(i); i = idx.text.indexOf(q, i + 1); }
        return r;
      }
      function nearest(list, at) {
        var best = list[0];
        list.forEach(function (i) { if (Math.abs(i - at) < Math.abs(best - at)) { best = i; } });
        return best;
      }
      var start = -1, word = -1, hits = all(s.quote);
      if (hits.length) {
        start = hits.length === s.total && s.ordinal < hits.length ? hits[s.ordinal] : nearest(hits, s.share * size);
        word = start + s.word;
      } else {
        var words = all(s.wordQuote);
        if (words.length) { word = nearest(words, s.wordShare * size); start = Math.max(0, word - s.word); }
      }
      if (word < 0 || word >= size) { return JSON.stringify(out); }
      function range(from, to) {
        var r = document.createRange();
        r.setStart(idx.nodes[from], idx.offs[from]);
        r.setEnd(idx.nodes[to - 1], idx.offs[to - 1] + 1);
        return r;
      }
      function path(el) {
        var parts = [];
        while (el && el.nodeType === 1 && el !== document.documentElement) {
          if (el === document.body) { parts.unshift("body"); break; }
          if (el.id && /^[A-Za-z][\\w-]*$/.test(el.id)) { parts.unshift("#" + el.id); break; }
          var i = 1, sib = el;
          while ((sib = sib.previousElementSibling)) { i++; }
          parts.unshift(el.tagName.toLowerCase() + ":nth-child(" + i + ")");
          el = el.parentElement;
        }
        return parts.join(" > ");
      }
      // The context grows until the quote with it occurs once in the element:
      // a sentence repeated inside one paragraph otherwise matches its first copy.
      function quote(r) {
        var el = r.commonAncestorContainer;
        if (el.nodeType !== 1) { el = el.parentElement; }
        var pre = document.createRange(), post = document.createRange();
        pre.setStart(el, 0); pre.setEnd(r.startContainer, r.startOffset);
        post.setStart(r.endContainer, r.endOffset); post.setEnd(el, el.childNodes.length);
        var full = el.textContent, head = pre.toString(), tail = post.toString(), text = r.toString();
        var n = 32, before, after;
        for (;;) {
          before = head.slice(-n); after = tail.slice(0, n);
          var whole = before + text + after, at = full.indexOf(whole);
          var unique = at < 0 || full.indexOf(whole, at + 1) < 0;
          if (unique || (n >= head.length && n >= tail.length) || n >= 8192) { break; }
          n *= 2;
        }
        return { selector: path(el), highlight: text, before: before, after: after, unique: unique };
      }
      var from = Math.min(size - 1, start + (s.underlineFrom || 0));
      out.sentence = quote(range(from, Math.min(size, from + s.length)));
      var spoken = range(word, Math.min(size, word + s.wordLength));
      out.word = quote(spoken);
      var rects = spoken.getClientRects(), b = null;
      for (var k = 0; k < rects.length && !b; k++) { if (rects[k].width > 0 || rects[k].height > 0) { b = rects[k]; } }
      if (!b) { return JSON.stringify(out); }
      var cx = b.left + b.width / 2, cy = b.top + b.height / 2;
      var pages = a.rtl ? Math.ceil((w - cx) / w) - 1 : Math.floor(cx / w);
      // A word on this page under the read-aloud bar: still this page (the bar
      // gets out of the way, the page does not turn).
      if (pages === 0 && a.covered > 0 && cy >= h * (1 - a.covered)) { out.covered = true; }
      out.pages = pages;
      out.position = pages >= 1 ? "after" : (pages <= -1 ? "before" : "visible");
      return JSON.stringify(out);
    }
    """
}

#if DEBUG
extension ReadiumReaderCoordinator {
    /// Whether an underline of group `readAloud` is (or, with `visible` false,
    /// is not) drawn on the page, waiting up to 3 s for Readium to draw it.
    func waitForUnderlineForTests(visible: Bool) async -> Bool {
        let script = """
        (function () {
          var w = window.innerWidth, h = window.innerHeight, shown = 0;
          document.querySelectorAll('[data-group="\(Self.readAloudDecorationGroup)"] [data-style="underline"] *')
            .forEach(function (box) {
              var r = box.getBoundingClientRect();
              if (r.width > 0 && r.right > 0 && r.left < w && r.bottom > 0 && r.top < h) { shown++; }
            });
          return shown;
        })();
        """
        var shown = !visible
        for _ in 0..<30 {
            guard let navigator = boundNavigator,
                  case .success(let value) = await evaluate(script, in: navigator),
                  let count = value as? Int else { return false }
            shown = count > 0
            if shown == visible { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return shown == visible
    }
}
#endif
#endif
