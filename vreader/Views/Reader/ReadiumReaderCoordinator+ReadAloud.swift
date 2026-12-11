// Purpose: Task 0126 — the first text on the page, where read aloud starts.
// Readium's `firstVisibleElementLocator` gives the whole first visible block's
// text, so a paragraph carried over from the previous page would be read from
// its beginning. This finds the first character actually on the page (a caret
// hit-test across the top of the page, checked against the viewport) and
// returns the text from there plus the text just before it. Readium's block
// text is the fallback.
//
// @coordinates-with: ReadiumEPUBHost+TTSFollow.swift (readAloudStartAnchor),
//   ReadiumReaderCoordinator+Script.swift (evaluate), TTSStartOffset.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator

/// Text at the top of the page on screen.
struct ReadAloudVisibleText: Sendable, Equatable {
    enum Source: String, Sendable {
        /// The first character on the page (caret hit-test).
        case caret
        /// Readium's first visible block (may begin on the previous page).
        case element
    }

    let text: String
    let before: String?
    let source: Source
}

extension ReadiumReaderCoordinator {
    /// Most characters of page text sent back. Only the first words are matched.
    nonisolated static let readAloudQuoteLength = 300

    /// The first text on the visible page, or nil when there is none to find.
    func firstVisibleText() async -> ReadAloudVisibleText? {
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
            source: .caret)
    }

    /// Scans the page top-down, left to right, for the first caret position in
    /// a text node whose character is inside the viewport, backs up to the start
    /// of that word, and returns `{text, before}` as a JSON string (or null).
    /// The quote comes from that text node only: joining nodes could glue or
    /// split words differently from the text read aloud.
    static let firstVisibleTextScript = """
    (function () {
      var w = window.innerWidth, h = window.innerHeight;
      function caretAt(x, y) {
        if (document.caretRangeFromPoint) { return document.caretRangeFromPoint(x, y); }
        if (!document.caretPositionFromPoint) { return null; }
        var p = document.caretPositionFromPoint(x, y);
        if (!p) { return null; }
        var r = document.createRange(); r.setStart(p.offsetNode, p.offset); return r;
      }
      function onPage(node, offset) {
        var r = document.createRange();
        r.setStart(node, offset); r.setEnd(node, Math.min(offset + 1, node.length));
        var b = r.getBoundingClientRect();
        return (b.width > 0 || b.height > 0) && b.right > 0 && b.left < w && b.bottom > 0 && b.top < h;
      }
      var node = null, offset = 0;
      var stepX = Math.max(12, w / 16);
      for (var y = 4; y < h && !node; y += 12) {
        for (var x = 4; x < w && !node; x += stepX) {
          var r = caretAt(x, y);
          if (!r || r.startContainer.nodeType !== 3) { continue; }
          var n = r.startContainer, o = r.startOffset;
          var rest = n.data.slice(o);
          if (!/\\S/.test(rest)) { continue; }
          o += rest.search(/\\S/);
          if (onPage(n, o)) { node = n; offset = o; }
        }
      }
      if (!node) { return null; }
      while (offset > 0 && /\\S/.test(node.data.charAt(offset - 1))) { offset--; }
      var before = node.data.slice(0, offset);
      var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      walker.currentNode = node;
      var prev;
      while (before.length < 200 && (prev = walker.previousNode())) { before = prev.data + " " + before; }
      return JSON.stringify({ text: node.data.slice(offset, offset + 600), before: before.slice(-200) });
    })();
    """
}
#endif
