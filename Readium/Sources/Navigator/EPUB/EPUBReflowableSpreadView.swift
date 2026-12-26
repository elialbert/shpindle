//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import ReadiumInternal
import ReadiumShared
import UIKit
import WebKit

/// Shpindle 0184: the reflowable page script, for tests that run its helpers
/// (`readium.selectionThrottle`) in a web view of their own.
public enum ReadiumPageScripts {
    public static var reflowable: String { EPUBReflowableSpreadView.reflowableScript }
}

/// A view rendering a spread of resources with a reflowable layout.
final class EPUBReflowableSpreadView: EPUBSpreadView {
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!

    static let reflowableScript = loadScript(named: "readium-reflowable")
    /// Shpindle 0173: content anchors (see `ContentAnchor`, `readium-anchor.js`).
    static let anchorScript = loadScript(named: "readium-anchor")
    /// Prefixed to every script that moves the page: a move made for the
    /// reader ends the sticky anchor, in the same call (no extra round trip).
    private static let unstick = "window.__vrAnchor && window.__vrAnchor.unstick();"

    /// Shpindle 0217: appended to a jump's script (by progression, tag or
    /// text) to stick the anchor of the page it landed on, in the same call.
    /// Before this a jump left the anchor unstuck until the next reported
    /// location stuck one, and a relayout in between (the line fit's inset,
    /// arriving just after the restore's own move) went unanswered: the page
    /// fell back to the chapter's first one, which the next location then
    /// stuck, reported and saved. An instant paged scroll has landed when its
    /// script returns; an animated one (or scroll mode, where the page script
    /// does not snap) still sticks on the next location, as before.
    private func stickAfterJump(animated: Bool) -> String {
        guard !animated, !viewModel.scroll else {
            return ""
        }
        // Shpindle 0253: and WebKit putting the older offset back is undone.
        return " window.__vrAnchor && (window.__vrAnchor.landed(), window.__vrAnchor.current());"
    }

    /// Shpindle 0239: turns the page while a selection is dragged, in place of
    /// WebKit's autoscroll (gated off in `setupWebView` while paginated).
    private lazy var selectionDragPager = SelectionDragPager(
        hostView: self,
        scrollView: scrollView,
        isEnabled: { [weak self] in
            guard let self else { return false }
            return !self.viewModel.scroll && self.isSpreadLoaded && self.isSpreadShown
        },
        turnPage: { [weak self] delta, finger in
            guard let self else { return }
            // Shpindle 0242: the app names this turn in its position trace.
            NotificationCenter.default.post(name: Notification.Name("ShpindleReadiumSelectionDragTurn"), object: nil)
            let point = self.convert(finger, to: self.webView)
            self.webView.callAsyncJavaScript(
                Self.selectionDragTurnScript,
                arguments: ["dx": Double(delta), "x": Double(point.x), "y": Double(point.y)],
                in: nil, in: .page
            )
        }
    )

    /// Shpindle 0239: one dwell turn of a selection drag. The same instant
    /// scroll as a tap turn (see `go(to:options:)`), then the selection is
    /// carried to the text under the finger on the new page, so a finger
    /// lifted right after a turn never leaves it ending on the page before.
    /// (On the iOS 27.2 simulator WebKit already re-places it after the scroll;
    /// this keeps the result from depending on that.) The finger sits in the margin, so the
    /// point steps inward until it is over text (the end of that line, or its
    /// start in the left margin). The end of the selection the point lies
    /// beyond moves; a point inside the selection changes nothing. A caret
    /// inside a word is moved to the word's edge, as a word selection would.
    /// Arguments: `dx` (points), `x`, `y` (the finger, viewport points).
    static let selectionDragTurnScript = """
    \(unstick)
    window.scrollBy({ left: dx, behavior: 'instant' });
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed || !document.caretRangeFromPoint) { return 0; }
    var width = window.innerWidth, height = window.innerHeight;
    var py = Math.min(Math.max(y, 1), height - 1);
    var step = x > width / 2 ? -6 : 6;
    var px = Math.min(Math.max(x, 1), width - 1);
    var caret = null;
    for (var i = 0; i < 60 && px > 0 && px < width; i++, px += step) {
        var r = document.caretRangeFromPoint(px, py);
        if (r && r.startContainer.nodeType === Node.TEXT_NODE && r.startContainer.data.trim().length > 0) {
            caret = r;
            break;
        }
    }
    if (!caret) { return 0; }
    var range = sel.getRangeAt(0);
    var node = caret.startContainer, offset = caret.startOffset;
    var order = range.comparePoint(node, offset);
    if (order === 0) { return 0; }
    var word = /[\\p{L}\\p{N}]/u;
    var text = node.data;
    while (order > 0 && offset < text.length && offset > 0 && word.test(text[offset - 1]) && word.test(text[offset])) { offset++; }
    while (order < 0 && offset > 0 && offset < text.length && word.test(text[offset - 1]) && word.test(text[offset])) { offset--; }
    if (order > 0) {
        sel.setBaseAndExtent(range.startContainer, range.startOffset, node, offset);
    } else {
        sel.setBaseAndExtent(range.endContainer, range.endOffset, node, offset);
    }
    return order;
    """

    required init(
        viewModel: EPUBNavigatorViewModel,
        spread: EPUBSpread,
        scripts: [WKUserScript],
        animatedLoad: Bool
    ) {
        super.init(
            viewModel: viewModel,
            spread: spread,
            scripts: [
                WKUserScript(source: Self.reflowableScript, injectionTime: .atDocumentStart, forMainFrameOnly: false),
                WKUserScript(source: Self.anchorScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true),
            ],
            animatedLoad: animatedLoad
        )
    }

    override func clear() {
        // Cleans up go to continuations (Shpindle 0178: in `releasePendingGoTo()`,
        // called by `super.clear()`).
        super.clear()

        scrollDidEnd()
        selectionDragPager.detach()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        selectionDragPager.attach(to: window)
    }

    override func selectionStateDidChange(hasSelection: Bool) {
        selectionDragPager.selectionDidChange(hasSelection: hasSelection)
    }

    override func setupWebView() {
        super.setupWebView()

        scrollView.bounces = false
        // Since iOS 16, the default value of alwaysBounceX seems to be true
        // for web views.
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false

        scrollView.isPagingEnabled = !viewModel.scroll

        // Shpindle 0239: WebKit's selection autoscroll slid paginated pages by
        // a few points at a time; the selection drag pager turns them instead.
        SelectionAutoscrollGate.install(on: webView, policy: .init { [weak self] in
            self?.viewModel.scroll ?? true
        })

        webView.translatesAutoresizingMaskIntoConstraints = false
        topConstraint = webView.topAnchor.constraint(equalTo: topAnchor)
        topConstraint.priority = .defaultHigh
        bottomConstraint = webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottomConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topConstraint, bottomConstraint,
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateContentInset()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateContentInset()
    }

    override func loadSpread() {
        guard spread.readingOrderIndices.count == 1 else {
            log(.error, "Only one document at a time can be displayed in a reflowable spread")
            return
        }
        let url = viewModel.url(to: spread.first.link)
        #if DEBUG
        if OpenBenchmark.webView === webView {
            OpenBenchmark.documentURL = url.url
            OpenBenchmark.mark("webLoadCalled", for: webView)
        }
        #endif
        webView.load(URLRequest(url: url.url))
    }

    override func applySettings() {
        super.applySettings()

        // Disables paginated mode if scroll is on.
        scrollView.isPagingEnabled = !viewModel.scroll

        updateContentInset()
    }

    override func layoutHoldDidEnd() {
        updateContentInset()
    }

    private func updateContentInset() {
        // Shpindle 0212: a spread held through a rotation keeps its layout.
        guard !isLayoutHeld else {
            return
        }
        let contentInset = delegate?.spreadViewContentInset(self) ?? .zero

        if viewModel.scroll {
            topConstraint.constant = 0
            bottomConstraint.constant = 0
            scrollView.contentInset = contentInset

        } else {
            topConstraint.constant = contentInset.top
            bottomConstraint.constant = -contentInset.bottom
            scrollView.contentInset = .zero
        }
    }

    override func convertPointToNavigatorSpace(_ point: CGPoint) -> CGPoint {
        var point = point
        if viewModel.scroll {
            if scrollView.contentOffset.x < 0 {
                point.x += abs(scrollView.contentOffset.x)
            }
            if scrollView.contentOffset.y < 0 {
                point.y += abs(scrollView.contentOffset.y)
            }
        }
        point.x += webView.frame.minX
        point.y += webView.frame.minY
        return point
    }

    override func convertRectToNavigatorSpace(_ rect: CGRect) -> CGRect {
        var rect = rect
        rect.origin = convertPointToNavigatorSpace(rect.origin)
        return rect
    }

    // MARK: - Location and progression

    override func progression(in index: ReadingOrder.Index) -> ClosedRange<Double> {
        guard
            spread.first.index == index,
            let progression = progression
        else {
            return 0 ... 0
        }
        return progression
    }

    override func spreadDidLoad() async {
        // Shpindle 0212: taken before the first suspension. The load's own
        // move below is the next one; any other is a newer move (a seek while
        // this loads), which the replay after the settle must not undo.
        let loadMove = moveCount &+ 1
        let link = spread.first.link
        if let linkJSON = try? link.jsonString() {
            await evaluateScript("readium.link = \(linkJSON);")
        }

        // Shpindle 0173: upstream waited a fixed 0.2 s here for the pagination
        // to settle, and 0.3 s after the move before showing the spread. Both
        // are now "fonts ready and two frames without a layout change"
        // (bounded at 1 s), and a locator with a content anchor is placed from
        // the live layout. The spread stays hidden until this returns.
        let location = pendingLocation
        #if DEBUG
        OpenBenchmark.mark("layoutWaitStart", for: webView)
        #endif
        if anchor(for: location.location) == nil {
            await settleLayout()
        }
        #if DEBUG
        OpenBenchmark.mark("layoutWaitEnd", for: webView)
        #endif
        await go(to: location.location, animated: location.animated)

        #if DEBUG
        OpenBenchmark.mark("scrollWaitStart", for: webView)
        defer { OpenBenchmark.mark("scrollWaitEnd", for: webView) }
        #endif
        if !location.location.isStart, anchor(for: location.location) == nil {
            // A progression move: let it apply before the spread is shown, then
            // hold the text it landed on through the next relayouts (a line fit,
            // late fonts), as an anchored position would be held.
            await settleLayout()
            #if DEBUG
            await Self.willReplayLoadProgression?(self)
            #endif
            // Shpindle 0212: a relayout during the settle (the host's line-fit
            // inset arrives about then) could leave the page clamped at the
            // start, and the text held would be page 1's. Moved again in the
            // settled layout (a no-op when it is already there), unless the
            // reader moved elsewhere meanwhile: the newer move wins.
            if
                moveCount == loadMove,
                case let .locator(locator) = location.location, !viewModel.scroll, isProgressionOnly(locator)
            {
                await scroll(toProgression: locator.locations.progression ?? 0, animated: false)
            }
            if case .locator = location.location, !viewModel.scroll {
                await evaluateScript("window.__vrAnchor && window.__vrAnchor.current() && 1;")
            }
        }
    }

    /// Shpindle 0212: moves started once loaded (the load's own included), so
    /// the load can tell whether a newer one started while it settled.
    private var moveCount = 0

    #if DEBUG
    /// Shpindle 0212, tests: awaited in a progression-only load after its
    /// settle, before the move is replayed.
    static var willReplayLoadProgression: ((EPUBReflowableSpreadView) async -> Void)?
    /// Shpindle 0212, tests: awaited in each move once loaded, after the
    /// scroll and before the move completes.
    static var willCompleteMove: ((EPUBReflowableSpreadView) async -> Void)?
    #endif

    /// Shpindle 0212: `isSpreadLoaded` turns true before the load's move;
    /// this, once that move (or any later one) is done.
    private var isLocationPlaced = false

    override var hasPlacedLocation: Bool { isLocationPlaced }

    /// Shpindle 0212: placed by its progression alone (`go(to locator:)`
    /// falls back to it without a highlight or fragment).
    private func isProgressionOnly(_ locator: Locator) -> Bool {
        locator.text.highlight == nil && (locator.locations.fragments.first ?? "").isEmpty
            && locator.locations.progression != nil
    }

    // MARK: - Content anchor (Shpindle 0173)

    /// The anchor to place for `location`: paginated reflowable only.
    private func anchor(for location: PageLocation) -> ContentAnchor? {
        guard !viewModel.scroll, case let .locator(locator) = location else { return nil }
        return ContentAnchor(locator: locator)
    }

    /// Fonts ready and two frames without a layout change (at most 1 s).
    private func settleLayout() async {
        _ = try? await webView.callAsyncJavaScript(
            "if (window.__vrAnchor) { await window.__vrAnchor.settle(); }",
            arguments: [:], in: nil, contentWorld: .page
        )
    }

    /// Settles, places the anchor's page from the live layout and makes the
    /// anchor sticky. False when it cannot be resolved in this resource.
    private func restore(anchor: ContentAnchor) async -> Bool {
        guard let result = try? await webView.callAsyncJavaScript(
            "return window.__vrAnchor ? await window.__vrAnchor.restore(a) : null",
            arguments: ["a": anchor.json], in: nil, contentWorld: .page
        ) as? [String: Any] else {
            return false
        }
        return result["page"] is NSNumber
    }

    /// The anchor of the page on screen, for a reported location: the sticky
    /// one while the reader has not moved, else the first visible character.
    /// Shpindle 0252: `progression` is the one it will be reported with. A new
    /// anchor read on another page does not become sticky.
    func currentContentAnchor(progression: Double?) async -> CurrentContentAnchor? {
        guard !viewModel.scroll, isSpreadLoaded else { return nil }
        guard
            case let .success(value) = await evaluateScript(
                "window.__vrAnchor ? window.__vrAnchor.current(\(progression.map { "\($0)" } ?? "")) : null"
            ),
            let fields = value as? [String: Any],
            let anchor = ContentAnchor(json: fields["anchor"])
        else {
            return nil
        }
        let page = (fields["page"] as? NSNumber)?.intValue ?? 0
        return CurrentContentAnchor(
            anchor: anchor,
            moved: fields["moved"] as? Bool ?? false,
            isHeld: fields["held"] as? Bool ?? false,
            page: page,
            expectedPage: (fields["expectedPage"] as? NSNumber)?.intValue ?? page
        )
    }

    struct CurrentContentAnchor {
        let anchor: ContentAnchor
        /// The page had to be put back on the anchor's page just now.
        let moved: Bool
        /// The anchor was already sticky before this read.
        let isHeld: Bool
        /// The page (0-based) the anchor was read on, and the page of the
        /// progression passed in (Shpindle 0252).
        let page: Int
        let expectedPage: Int
    }

    /// After layout settles: the sticky anchor put back on screen and checked.
    func settledContentAnchor() async -> ContentAnchorCheck? {
        guard !viewModel.scroll, isSpreadLoaded else { return nil }
        let value = try? await webView.callAsyncJavaScript(
            "return window.__vrAnchor ? await window.__vrAnchor.settled() : null",
            arguments: [:], in: nil, contentWorld: .page
        )
        return ContentAnchorCheck(json: value, reason: "settled", href: spread.first.link.href)
    }

    /// The reader started dragging the page: it is moving, so the anchor stops
    /// being sticky (the location reported once it stops sticks the new one).
    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        super.scrollViewWillBeginDragging(scrollView)
        selectionDragPager.scrollViewWillBeginDragging()
        guard isSpreadLoaded else { return }
        webView.evaluateJavaScript(Self.unstick)
    }

    #if DEBUG
    private func anchorDidCheck(_ body: Any) {
        guard let check = ContentAnchorCheck(json: body, href: spread.first.link.href) else { return }
        delegate?.spreadView(self, didCheckContentAnchor: check)
    }
    #endif

    /// Shpindle 0253: the page script put back a page WebKit had replaced with
    /// an older one.
    private func revertDidRepair(_ body: Any) {
        guard
            let fields = body as? [String: Any],
            let from = (fields["from"] as? NSNumber)?.intValue,
            let to = (fields["to"] as? NSNumber)?.intValue,
            let source = (fields["src"] as? String).flatMap(PageRevertRepair.Source.init(rawValue:))
        else {
            return
        }
        delegate?.spreadView(self, didRepairRevert: PageRevertRepair(from: from, to: to, source: source))
        // The progression may now be the one before the revert, which reads as
        // "nothing moved" even if that page was never reported (at an open,
        // the host would wait for its first location for ever).
        mustNotifyPages = true
        setNeedsNotifyPagesDidChange()
    }

    /// Shpindle 0253: tell the delegate once the scrolling has ended, even if
    /// the progression is back to what it was.
    private var mustNotifyPages = false

    override func go(to direction: EPUBSpreadView.Direction, options: NavigatorGoOptions) async -> Bool {
        selectionDragPager.pageWillMoveForReader()
        guard !viewModel.scroll else {
            return await super.go(to: direction, options: options)
        }

        let factor: CGFloat = {
            switch direction {
            case .left:
                return -1
            case .right:
                return 1
            }
        }()

        guard scrollView.bounds.width > 0 else { return false }
        let offsetX = scrollView.bounds.width * factor
        let targetX = round((scrollView.contentOffset.x + offsetX) / offsetX) * offsetX
        let hasTargetPage = 0 ..< scrollView.contentSize.width ~= targetX

        // Shpindle 0253: an instant turn is made and counted by the page script.
        // WebKit can put an older offset back over a turn (or not have passed
        // the last one on to the scroll view yet), so this view's own offset
        // may be neither the page the reader is on nor tell the chapter's edge.
        // The script also undoes such a revert once the turn has landed.
        if !options.animated, isSpreadLoaded, scrollView.contentSize.width > 0,
           case let .success(value) = await evaluateScript("window.__vrAnchor ? window.__vrAnchor.turn(\(offsetX)) : null"),
           let turned = value as? Bool
        {
            return turned
        }

        guard hasTargetPage else {
            return false
        }

        // We use JavaScript instead of `UIScrollView.setContentOffset()` to
        // prevent glitches when turning pages without animation.
        // See https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        //
        // `scrollBy` is used instead of `scrollTo` because RTL content uses
        // negative `window.scrollX` values in WKWebView, whereas UIKit's
        // `contentOffset.x` is always non-negative. A relative displacement
        // (`offsetX`) is coordinate-system agnostic and works for both LTR and
        // RTL.
        let behavior = options.animated ? "smooth" : "instant"
        await evaluateScript("\(Self.unstick) window.scrollBy({ left: \(offsetX), behavior: '\(behavior)' });")

        if options.animated {
            // Waits for the scroll animation to finish.
            await withCheckedContinuation { continuation in
                let request = ScrollAnimationRequest(continuation)
                pendingScrollAnimation?.resume()
                pendingScrollAnimation = request

                // Safety net in case `scrollDidEnd` never fires. The identity
                // check on `request` ensures a stale timeout from a previous
                // request does not resume a newer one.
                Task { @MainActor in
                    try? await Task.sleep(seconds: 0.8)
                    scrollDidEnd(for: request)
                }
            }
        }

        return true
    }

    private struct PendingLocation {
        var location: PageLocation
        var animated: Bool
    }

    /// Location to scroll to in the resource once the page is loaded.
    private var pendingLocation: PendingLocation = .init(location: .start, animated: false)

    override func go(to location: PageLocation, animated: Bool) async {
        guard isSpreadLoaded else {
            // Shpindle 0178: a spread that will never load does not wait.
            guard !hasStoppedLoading else {
                return
            }
            // Delays moving to the location until the document is loaded.
            pendingLocation = PendingLocation(location: location, animated: animated)

            await waitGoToCompletion()
            return
        }

        moveCount &+= 1
        selectionDragPager.pageWillMoveForReader()
        switch location {
        case let .locator(locator):
            await go(to: locator, animated: animated)
        case .start:
            await scroll(toProgression: 0, animated: animated)
        case .end:
            await scroll(toProgression: 1, animated: animated)
        }

        #if DEBUG
        await Self.willCompleteMove?(self)
        #endif
        // Shpindle 0212: the first move once loaded is the load's own.
        isLocationPlaced = true
        didCompleteGoTo()
    }

    private func waitGoToCompletion() async {
        await goToWaiters.wait(cancelledValue: ())
    }

    private func didCompleteGoTo() {
        releasePendingGoTo()
    }

    private var pendingScrollAnimation: ScrollAnimationRequest?

    /// Represents an in-flight animated page turn, waiting for the scroll
    /// animation to settle before completing.
    private class ScrollAnimationRequest {
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
        }

        /// Resumes the continuation. Safe to call multiple times; only the
        /// first call has any effect.
        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }

    private func scrollDidEnd(for request: ScrollAnimationRequest? = nil) {
        guard request == nil || pendingScrollAnimation === request else {
            return
        }
        pendingScrollAnimation?.resume()
        pendingScrollAnimation = nil
    }

    @discardableResult
    private func go(to locator: Locator, animated: Bool) async -> Bool {
        if !["", "#"].contains(locator.href.string) {
            guard
                let index = viewModel.readingOrder.firstIndexWithHREF(locator.href),
                spread.contains(index: index)
            else {
                log(.warning, "The locator's href is not in the spread")
                return false
            }
        }

        // Shpindle 0173: an anchored locator (a reopen, a synced position) is
        // placed from the live layout; its progression is the fallback.
        if let anchor = ContentAnchor(locator: locator), !viewModel.scroll, await restore(anchor: anchor) {
            return true
        }

        if locator.text.highlight != nil {
            return await scroll(toLocator: locator, animated: animated)
            // TODO: find the first fragment matching a tag ID (need a regex)
        } else if let id = locator.locations.fragments.first, !id.isEmpty {
            return await scroll(toTagID: id, animated: animated)
        } else {
            let progression = locator.locations.progression ?? 0
            return await scroll(toProgression: progression, animated: animated)
        }
    }

    /// Scrolls at given progression (from 0.0 to 1.0)
    @discardableResult
    private func scroll(toProgression progression: Double, animated: Bool) async -> Bool {
        guard progression >= 0, progression <= 1 else {
            log(.warning, "Scrolling to invalid progression \(progression)")
            return false
        }

        // Note: The JS layer does not take into account the scroll view's content inset. So it can't be used to reliably scroll to the top or the bottom of the page in scroll mode.
        if viewModel.scroll, !viewModel.verticalText, [0, 1].contains(progression) {
            var contentOffset = scrollView.contentOffset
            contentOffset.y = (progression == 0)
                ? -scrollView.contentInset.top
                : (scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
            scrollView.contentOffset = contentOffset
            return true
        } else {
            let dir = viewModel.readingProgression.rawValue
            await evaluateScript(
                "\(Self.unstick) readium.scrollToPosition(\'\(progression)\', \'\(dir)\', \(animated));"
                    + stickAfterJump(animated: animated)
            )
            return true
        }
    }

    /// Scrolls at the tag with ID `tagID`.
    @discardableResult
    private func scroll(toTagID tagID: String, animated: Bool) async -> Bool {
        let result = await evaluateScript(
            "(() => { \(Self.unstick) const moved = readium.scrollToId(\'\(tagID)\', \(animated));"
                + stickAfterJump(animated: animated) + " return moved; })()"
        )
        switch result {
        case let .success(value):
            return (value as? Bool) ?? false
        case let .failure(error):
            log(.error, error)
            return false
        }
    }

    /// Scrolls at the snippet matching the given text context.
    @discardableResult
    private func scroll(toLocator locator: Locator, animated: Bool) async -> Bool {
        guard let json = try? locator.jsonString() else {
            return false
        }
        let result = await evaluateScript(
            "(() => { \(Self.unstick) const moved = readium.scrollToLocator(\(json), \(animated));"
                + stickAfterJump(animated: animated) + " return moved; })()"
        )
        switch result {
        case let .success(value):
            return (value as? Bool) ?? false
        case let .failure(error):
            log(.error, error)
            return false
        }
    }

    // MARK: - Progression

    /// Current progression range in the page.
    private var progression: ClosedRange<Double>?
    /// To check if a progression change was cancelled or not.
    private var previousProgression: ClosedRange<Double>?

    /// Called by the javascript code to notify that scrolling ended.
    private func progressionDidChange(_ body: Any) {
        guard
            isSpreadLoaded,
            let body = body as? [String: Any],
            var firstProgression = body["first"] as? Double,
            var lastProgression = body["last"] as? Double
        else {
            return
        }
        precondition(firstProgression <= lastProgression)
        firstProgression = min(max(firstProgression, 0.0), 1.0)
        lastProgression = min(max(lastProgression, 0.0), 1.0)

        if previousProgression == nil {
            previousProgression = progression
        }
        progression = firstProgression ... lastProgression

        setNeedsNotifyPagesDidChange()
    }

    /// Shpindle 0198: the page's progression read now, as `onScroll` in
    /// `utils.js` computes it, instead of an animation frame after the last
    /// scroll (when the page script posts `progressionChanged`). Paginated
    /// only: the anchor scrolls that make the posted one late are paginated.
    func readProgressionFromPage() async {
        guard isSpreadLoaded, !viewModel.scroll else { return }
        let script = """
            (function () {
                var root = document.scrollingElement;
                if (!root || root.scrollWidth === 0 || root.scrollHeight === 0) { return null; }
                var x = Math.abs(window.scrollX);
                return { first: x / root.scrollWidth, last: (x + window.innerWidth) / root.scrollWidth };
            })()
            """
        guard case let .success(body) = await evaluateScript(script), body is [String: Any] else { return }
        progressionDidChange(body)
    }

    private func setNeedsNotifyPagesDidChange() {
        // Makes sure we always receive the "ending scroll" event.
        // ie. https://stackoverflow.com/a/1857162/1474476
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(notifyPagesDidChange), object: nil)
        perform(#selector(notifyPagesDidChange), with: nil, afterDelay: 0.3)
    }

    @objc private func notifyPagesDidChange() {
        guard (mustNotifyPages && progression != nil) || previousProgression != progression else {
            return
        }
        mustNotifyPages = false
        previousProgression = nil

        scrollDidEnd()
        delegate?.spreadViewPagesDidChange(self)
    }

    // MARK: - Scripts

    override func registerJSMessages() {
        super.registerJSMessages()
        registerJSMessage(named: "progressionChanged") { [weak self] in self?.progressionDidChange($0) }
        registerJSMessage(named: "turnRevertRepaired") { [weak self] in self?.revertDidRepair($0) }
        // Shpindle 0181: the anchor checks feed a DEBUG invariant only. The page
        // script measures and posts them only while this handler exists, so a
        // release build does none of that work on a restore or relayout.
        #if DEBUG
        registerJSMessage(named: "anchorChecked") { [weak self] in self?.anchorDidCheck($0) }
        #endif
    }

    // MARK: - WKNavigationDelegate

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(webView, didFinish: navigation)

        // Fixes https://github.com/readium/r2-navigator-swift/issues/141 by disabling the native
        // double-tap gesture.
        // It's an acceptable fix because reflowable resources are not supposed to handle double-tap
        // since there's no zooming capabilities. This doesn't prevent JavaScript to handle
        // double-tap manually.
        webView.removeDoubleTapGestureRecognizer()
    }

    // MARK: - UIScrollViewDelegate

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Shpindle 0239: during a selection drag the page stays on its boundary.
        selectionDragPager.scrollViewDidScroll(scrollView)
        super.scrollViewDidScroll(scrollView)
        setNeedsNotifyPagesDidChange()
    }
}
