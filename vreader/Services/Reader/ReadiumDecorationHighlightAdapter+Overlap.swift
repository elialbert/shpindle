// Purpose: Task 0166 — which annotations are under an EPUB tap, asked of the
// page itself. Readium activates one decoration per tap; this hit-tests the tap
// point against the rendered text range of every decoration in the own and
// teammate groups (the ranges Readium anchored, so a repeated sentence or the
// unshared part of a quote is never a false overlap, and a 1-3 character
// overlap still counts). A badge tap lists every annotation whose range
// overlaps the badge's annotation.
//
// Key decisions:
// - Readium gives the tap point in the navigator view's space (its JS click
//   point plus the web view's origin); converting it into the web view under it
//   gives the page's client coordinates back.
// - The script reads Readium's own decoration groups (`readium.getDecorations`)
//   and runs through `callAsyncJavaScript` with the point and id as arguments, so
//   no untrusted id is pasted into script text.
// - When the page cannot be asked (no point, no web view there, a fixed-layout
//   wrapper without Readium's groups, a script error), the overlap falls back to
//   quote text (task 0164's rule).
// - Taps resolved after the reader closed or rebound its navigator are dropped.
//
// @coordinates-with: ReadiumDecorationHighlightAdapter.swift,
//   ReadiumDecorationHighlightAdapter+Teammates.swift, AnnotationOverlap.swift

#if canImport(UIKit)
import Foundation
import UIKit
import WebKit
import ReadiumNavigator

extension ReadiumDecorationHighlightAdapter {

    /// The annotation behind a decoration id in the own or teammate group; nil for
    /// anything else.
    nonisolated static func annotationRef(forDecorationId id: String) -> AnnotationRef? {
        if let uuid = UUID(uuidString: id) { return .own(uuid) }
        return teammateAnnotationId(fromDecorationId: id).map(AnnotationRef.teammate)
    }

    /// Resolves a decoration tap: the overlap popover when more than one annotation
    /// is at the spot, else `single` (the tapped annotation's own card).
    func presentTap(
        tapped: AnnotationRef, decorationId: String, point: CGPoint?, rect: CGRect,
        single: @escaping @MainActor () -> Void
    ) {
        let boundTo = navigator.map { $0 as AnyObject }
        let host = hostView
        Task { @MainActor [weak self] in
            let hit = await Self.renderedHits(
                at: point, in: host, badgeId: decorationId.hasSuffix(ReadiumTeammateBadge.suffix) ? decorationId : nil)
            // The reader closed or rebound while the page answered: the tap is stale.
            guard let self, let current = self.navigator, (current as AnyObject) === boundTo else { return }
            let refs = hit.map { $0.compactMap(Self.annotationRef(forDecorationId:)) }
            if self.postOverlapIfAny(tapped: tapped, hit: refs, rect: rect) { return }
            single()
        }
    }

    /// Decoration ids under `point` (navigator-view coordinates), or overlapping the
    /// badge's annotation for a badge tap. Nil when the page cannot be asked.
    static func renderedHits(at point: CGPoint?, in host: UIView?, badgeId: String?) async -> [String]? {
        guard let point, let host, let webView = webView(at: point, in: host) else { return nil }
        let client = webView.convert(point, from: host)
        let arguments: [String: Any] = [
            "x": Double(client.x), "y": Double(client.y), "badge": badgeId ?? "",
            "groups": [group, teammateGroup],
        ]
        return await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript(hitTestScript, arguments: arguments, in: nil, in: .page) { result in
                guard case .success(let value) = result, let ids = value as? [String] else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: Array(ids.prefix(Self.maxHits)))
            }
        }
    }

    /// Bounded: a page has at most a few hundred decorations.
    nonisolated static let maxHits = 500

    /// The shown web view under `point`. Readium keeps neighbouring chapters loaded
    /// off screen and hides one that is still loading.
    static func webView(at point: CGPoint, in root: UIView) -> WKWebView? {
        var pending = [root]
        while let view = pending.popLast() {
            if let webView = view as? WKWebView {
                if isShown(webView), webView.scrollView.alpha > 0.01,
                   webView.convert(webView.bounds, to: root).contains(point) {
                    return webView
                }
                continue
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    private static func isShown(_ view: UIView) -> Bool {
        var next: UIView? = view
        while let current = next {
            if current.isHidden || current.alpha < 0.01 { return false }
            next = current.superview
        }
        return true
    }

    /// Body for `callAsyncJavaScript` (arguments `x`, `y`, `badge`, `groups`).
    /// Returns the ids of decorations whose text range has a client rect under the
    /// point (1px slop, as Readium's own hit test), skipping badges; for a badge
    /// tap, those whose range overlaps the badge's. Null when Readium's groups are
    /// not in this frame.
    nonisolated static let hitTestScript = """
    if (!window.readium || typeof readium.getDecorations !== 'function') { return null; }
    var slop = 1;
    function under(range) {
        var rects = range.getClientRects();
        for (var i = 0; i < rects.length; i++) {
            var r = rects[i];
            if (r.width <= 0 && r.height <= 0) { continue; }
            if (x >= r.left - slop && x <= r.right + slop && y >= r.top - slop && y <= r.bottom + slop) {
                return true;
            }
        }
        return false;
    }
    function overlaps(a, b) {
        try {
            return a.compareBoundaryPoints(Range.END_TO_START, b) < 0
                && a.compareBoundaryPoints(Range.START_TO_END, b) > 0;
        } catch (e) { return false; }
    }
    var items = [];
    groups.forEach(function (name) {
        var group = readium.getDecorations(name);
        (group && group.items || []).forEach(function (item) {
            if (item && item.range && item.decoration) { items.push(item); }
        });
    });
    var anchor = null;
    if (badge) {
        items.forEach(function (item) { if (item.decoration.id === badge) { anchor = item.range; } });
        if (!anchor) { return null; }
    }
    var out = [];
    items.forEach(function (item) {
        var id = String(item.decoration.id);
        if (id.slice(-6) === ':badge') { return; }
        if (anchor ? overlaps(item.range, anchor) : under(item.range)) { out.push(id); }
    });
    return out;
    """
}
#endif
