// Purpose: Probe for the text at the top of the page on screen
// (task 0127). A page index only says which column is shown. When the chapter
// paginates differently, the same index holds different text, so reopen
// checks compare this text, not the index.
//
// Key decisions:
// - Character-precise: the first character of the first text node that has a
//   box inside the viewport. A paragraph that started on the previous page is
//   cut at the column edge.
// - Text nodes are found by halving (their columns run in document order), so
//   a probe near the end of a long chapter measures a few nodes, not all.
// - Paged layout only. The viewport is one page wide, so a box is on this page
//   when it overlaps 0..<innerWidth.
// - Whitespace is collapsed and the result capped at `length` characters.
//
// Task 0242: also in release builds, for PositionTrace (top words of the page).
//
// @coordinates-with: ReaderRenderRecorder.swift, ReaderReopenDiagnostics.swift, PositionTrace.swift

import Foundation

enum ReaderFirstVisibleText {
    static let length = 48

    static let script = """
    (() => {
        const body = document.body;
        if (!body) return "";
        const vw = window.innerWidth;
        const onPage = r => r.width > 0 && r.right > 0.5 && r.left < vw - 0.5;
        const walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT, {
            acceptNode: n => /\\S/.test(n.data) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP
        });
        const range = document.createRange();
        const charBox = (node, i) => {
            range.setStart(node, i);
            range.setEnd(node, i + 1);
            return range.getClientRects()[0];
        };
        // Text nodes run through the columns in document order: find the first
        // one that reaches this page by halving, not by measuring every node.
        const nodes = [];
        let node;
        while ((node = walker.nextNode())) nodes.push(node);
        // A node without boxes (hidden text) is judged by the next one that has some.
        const reaches = index => {
            for (let i = index; i < nodes.length; i++) {
                range.selectNodeContents(nodes[i]);
                const boxes = range.getClientRects();
                if (boxes.length > 0) return boxes[boxes.length - 1].right > 0.5;
            }
            return true;
        };
        let first = 0, last = nodes.length;
        while (first < last) {
            const mid = (first + last) >> 1;
            if (reaches(mid)) last = mid; else first = mid + 1;
        }
        let out = "";
        for (let i = first; i < nodes.length; i++) {
            node = nodes[i];
            range.selectNodeContents(node);
            const boxes = Array.from(range.getClientRects());
            if (!out) {
                if (!boxes.some(onPage)) {
                    if (boxes.length && boxes[0].left >= vw) break;
                    continue;
                }
                let lo = 0, hi = node.length - 1;
                while (lo < hi) {
                    const mid = (lo + hi) >> 1;
                    const box = charBox(node, mid);
                    if (box && box.right > 0.5) hi = mid; else lo = mid + 1;
                }
                out = node.data.slice(lo);
            } else {
                out += " " + node.data;
            }
            out = out.replace(/\\s+/g, " ").trimStart();
            if (out.length >= \(length)) break;
        }
        return out.slice(0, \(length)).trim();
    })()
    """
}
