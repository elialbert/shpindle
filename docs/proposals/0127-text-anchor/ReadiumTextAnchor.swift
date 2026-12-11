// Purpose: Keep the reading place by its text, not only its progression
// (task 0127). Readium reports a paged position as a chapter progression: the
// start of the page as a fraction of the chapter. That lands on the same text
// only while the chapter paginates the same way. A new build, a settings
// change or another device lays it out anew, and the progression then points
// into the page before or after the one that was read (Eli: "one before and
// one after"). So the text at the top of the page is saved with the position,
// and a reopen checks that the page it shows holds that text.
//
// Key decisions:
// - The anchor is the standard Locator `text` (highlight, with before/after
//   context), so it travels with the position through storage and sync.
// - The restore itself still runs on the progression (its fast paths prove a
//   page by progression). The anchor is split off before it and checked once
//   the progression has landed; only a miss moves the page, while covered.
// - Offsets are over the chapter's raw text nodes, the same walk for saving
//   and finding, so whitespace handling cannot disagree between the two.
// - Saved text is untrusted (it can come from the server): bounded, passed to
//   JavaScript as JSON, and a quote that is not found leaves the page alone.
// - Paged, left-to-right reflowable chapters only. Anything else keeps the
//   progression.
//
// @coordinates-with: ReadiumReaderCoordinator+TextAnchor.swift,
//   ReadiumReaderCoordinator+Restore.swift, ReadiumNavigatorRepresentable.swift

import Foundation
import ReadiumShared

enum ReadiumTextAnchor {
    /// Characters of quote, and of context on each side.
    static let quoteLength = 32
    /// Longest saved field used to find a page. Longer ones are cut.
    static let maxFieldLength = 256

    /// A page of a chapter.
    struct Page: Equatable {
        let index: Int
        let count: Int
    }

    // MARK: - Locators

    /// The restore target without its text, and that text. Readium would find
    /// a page by its quote itself, but the open paths prove a page by its
    /// progression and need a target without one.
    static func splitForRestore(
        _ locator: ReadiumShared.Locator?
    ) -> (target: ReadiumShared.Locator?, anchor: ReadiumShared.Locator.Text?) {
        guard let locator, let anchor = usable(locator.text) else { return (locator, nil) }
        return (locator.copy(text: { $0 = ReadiumShared.Locator.Text() }), anchor)
    }

    /// `locator` carrying the text at the top of its page.
    static func anchored(
        _ locator: ReadiumShared.Locator, with text: ReadiumShared.Locator.Text
    ) -> ReadiumShared.Locator {
        locator.copy(text: { $0 = text })
    }

    /// The position of `page`: its start as a chapter progression, as Readium
    /// reports a page. The whole-book figures are left for Readium's next report.
    static func locator(
        _ locator: ReadiumShared.Locator, at page: Page
    ) -> ReadiumShared.Locator {
        locator.copy(
            locations: { $0.progression = Double(page.index) / Double(max(page.count, 1)) },
            text: { $0 = ReadiumShared.Locator.Text() })
    }

    /// A text worth finding: a non-empty quote, every field bounded.
    static func usable(_ text: ReadiumShared.Locator.Text) -> ReadiumShared.Locator.Text? {
        guard let highlight = text.highlight, highlight.contains(where: { !$0.isWhitespace }) else { return nil }
        func cut(_ value: String?, keepingEnd: Bool) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return String(keepingEnd ? value.suffix(maxFieldLength) : value.prefix(maxFieldLength))
        }
        return ReadiumShared.Locator.Text(
            after: cut(text.after, keepingEnd: false),
            before: cut(text.before, keepingEnd: true),
            highlight: cut(highlight, keepingEnd: false))
    }

    // MARK: - Page scripts

    /// The text at the top of the page on screen, as `[before, highlight, after]`,
    /// or null when the page has none (an image) or the chapter is not paged LTR.
    static let captureScript = """
    (() => {
        \(sharedScript)
        const at = firstVisibleOffset();
        if (at === null) return null;
        const text = chapterText().text;
        const start = Math.max(0, at - \(quoteLength));
        return [text.slice(start, at), text.slice(at, at + \(quoteLength)),
                text.slice(at + \(quoteLength), at + \(2 * quoteLength))];
    })()
    """

    /// The page holding the start of `text`, as `[page, pages]`, or null when the
    /// quote is not found once in the chapter.
    static func locateScript(_ text: ReadiumShared.Locator.Text) -> String? {
        guard let text = usable(text),
              let data = try? JSONSerialization.data(
                withJSONObject: [text.before ?? "", text.highlight ?? "", text.after ?? ""]),
              let arguments = String(data: data, encoding: .utf8) else { return nil }
        return """
        (() => {
            \(sharedScript)
            const [before, highlight, after] = \(arguments);
            const chapter = chapterText();
            const text = chapter.text;
            const once = (needle, shift) => {
                if (!needle) return null;
                const first = text.indexOf(needle);
                if (first < 0 || text.indexOf(needle, first + 1) >= 0) return null;
                return first + shift;
            };
            let at = once(before + highlight + after, before.length);
            if (at === null) at = once(before + highlight, before.length);
            if (at === null) at = once(highlight + after, 0);
            if (at === null) at = once(highlight, 0);
            if (at === null) return null;
            const vw = window.innerWidth;
            for (let i = 0; i < chapter.nodes.length; i++) {
                const entry = chapter.nodes[i];
                if (at >= entry.end) continue;
                // The first character from here that has a box.
                for (let node = i; node < chapter.nodes.length; node++) {
                    const current = chapter.nodes[node];
                    const from = node === i ? at - current.start : 0;
                    for (let offset = from; offset < current.node.length; offset++) {
                        const box = charBox(current.node, offset);
                        if (!box) continue;
                        const page = Math.floor((box.left + window.scrollX) / vw + 0.001);
                        const pages = Math.max(1, Math.round(document.scrollingElement.scrollWidth / vw));
                        return [Math.min(Math.max(page, 0), pages - 1), pages];
                    }
                }
                return null;
            }
            return null;
        })()
        """
    }

    /// Helpers both scripts share. Paged, left-to-right documents only.
    private static let sharedScript = """
    const pagedLTR = () => {
        const root = document.scrollingElement;
        if (!document.body || !root || window.innerWidth <= 0) return false;
        if (getComputedStyle(document.documentElement).direction === "rtl") return false;
        // Paged: the chapter runs sideways in columns, never downwards.
        return root.scrollHeight <= window.innerHeight + 1;
    };
    const range = document.createRange();
    const charBox = (node, i) => {
        range.setStart(node, i);
        range.setEnd(node, i + 1);
        const box = range.getClientRects()[0];
        return box && box.width > 0 ? box : null;
    };
    const chapterText = () => {
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        const nodes = [];
        let text = "", node;
        while ((node = walker.nextNode())) {
            nodes.push({ node, start: text.length, end: text.length + node.data.length });
            text += node.data;
        }
        return { text, nodes };
    };
    const firstVisibleOffset = () => {
        if (!pagedLTR()) return null;
        const vw = window.innerWidth;
        const onPage = r => r.width > 0 && r.right > 0.5 && r.left < vw - 0.5;
        for (const entry of chapterText().nodes) {
            if (!/\\S/.test(entry.node.data)) continue;
            range.selectNodeContents(entry.node);
            const boxes = Array.from(range.getClientRects());
            if (!boxes.some(onPage)) {
                if (boxes.length && boxes[0].left >= vw) return null;
                continue;
            }
            let lo = 0, hi = entry.node.length - 1;
            while (lo < hi) {
                const mid = (lo + hi) >> 1;
                const box = charBox(entry.node, mid);
                if (box && box.right > 0.5) hi = mid; else lo = mid + 1;
            }
            return entry.start + lo;
        }
        return null;
    };
    """

    // MARK: - Decoding

    static func decodeCapture(_ value: Any?) -> ReadiumShared.Locator.Text? {
        guard let fields = value as? [Any], fields.count == 3,
              let before = fields[0] as? String, let highlight = fields[1] as? String,
              let after = fields[2] as? String else { return nil }
        return usable(ReadiumShared.Locator.Text(after: after, before: before, highlight: highlight))
    }

    static func decodePage(_ value: Any?) -> Page? {
        guard let fields = value as? [Any], fields.count == 2,
              let index = (fields[0] as? NSNumber)?.intValue,
              let count = (fields[1] as? NSNumber)?.intValue,
              count >= 1, (0..<count).contains(index) else { return nil }
        return Page(index: index, count: count)
    }
}
