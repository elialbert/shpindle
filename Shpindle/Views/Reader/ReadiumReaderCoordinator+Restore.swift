// Purpose: Keep a reopened EPUB covered until its saved place is on screen
// with the line fit, its ink and its highlights (tasks 0047, 0050, 0173).
//
// Task 0173: Readium places the saved position itself. A locator carrying a
// content anchor (a place in the text) is resolved from the live layout during
// the spread load, before the page is shown, and stays on screen through later
// relayouts (the line fit's inset, late fonts, rotation, a font size change)
// until the reader moves. An old position without an anchor is placed by its
// progression, and the text it lands on is held the same way. So the restore
// here no longer searches for the page: it waits for the line fit, applies an
// old position's progression once more in the fitted layout, asks Readium to
// put the anchor back once layout settles (the DEBUG invariant checks it), and
// uncovers. What it replaced: the open probe and its bridge/pull fast paths,
// the 100 ms re-`go` loop, the width-change and typography restores, and the
// progression page check (`ReadiumRestoreCheck`).
//
// Page turns are ignored while the cover is up. Only the app's own turns and
// jumps end a restore early. A relayout (rotation) restore is not covered
// (task 0212): Readium keeps the page in view through a spread reload.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReadiumReaderCoordinator+LineFit.swift,
//   Readium/Sources/Navigator/EPUB/EPUBReflowableSpreadView.swift

#if canImport(UIKit)
import Foundation
import WebKit
import ReadiumNavigator
import ReadiumShared
import QuartzCore

extension ReadiumReaderCoordinator {
    /// Masks the navigator, leaving the reader's own background showing. A
    /// mask, unlike `alpha` or `isHidden`, still lets taps and swipes through.
    func coverPageUntilRestored(_ navigator: EPUBNavigatorViewController) {
        navigator.view.layer.mask = CALayer()
        revealFallbackTask?.cancel()
        revealFallbackTask = Task { @MainActor [weak self, delay = revealFallbackDelay] in
            // A chapter that never loads must not stay blank.
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.revealFromFallback()
        }
    }

    func revealFromFallback() {
        ReaderOpenTrace.mark("restoreFallback")
        layoutPerformance?.mark("restoreFallback")
        revealPage()
        releaseNeighbourPreload()
    }

    /// Task 0178: the open is done, so Readium may load the neighbouring
    /// spreads it held back (`holdsNeighbourPreloadUntilReleased`, off in the
    /// app for now: a no-op then). Readium itself waits until the current
    /// spread is shown, so calling this before that is safe. Not from `detach()`: a closing
    /// reader has no use for them.
    func releaseNeighbourPreload() {
        #if DEBUG
        // UI tests: keep the hold they asked for, so every turn to a neighbour
        // loads it on demand.
        if ProcessInfo.processInfo.arguments.contains("--hold-neighbour-preload") { return }
        #endif
        boundNavigator?.releaseNeighbourPreload()
    }

    var isPageCovered: Bool { boundNavigator?.view.layer.mask != nil }

    func revealPage() {
        hasRevealedPage = true
        revealFallbackTask?.cancel()
        revealFallbackTask = nil
        boundNavigator?.view.layer.mask = nil
        ReaderOpenTrace.mark("reveal")
        positionTraceRevealed()
        #if DEBUG
        reopenDiagnosticsRevealed()
        #endif
        // Task 0214: a cold restore's marks, relative to its first frame.
        OpenRestoreTimeline.revealed()
        snapshotModel?.dismiss()
        ReaderOpenTrace.end()
        if let trace = layoutPerformance {
            layoutPerformance = nil
            trace.mark("reveal")
            trace.finish()
        }
    }

    /// A width change (rotation) refits the lines once Readium has relaid the
    /// chapter out. The place is Readium's to keep (the sticky anchor). When
    /// Readium reloads the spread for the new width (two-page spreads on or
    /// off), it keeps the page that was on screen up until the reloaded one is
    /// shown at the anchor (task 0212), so the page is not covered: task
    /// 0056's rotation cover is gone. Meanwhile locations are not passed on;
    /// a turn or jump ends the relayout restore (Readium waits for the
    /// reloaded spread before turning).
    func refitOnWidthChange(of navigator: EPUBNavigatorViewController) {
        observedWidth = navigator.view.bounds.width
        widthObservation = navigator.view.layer.observe(\.bounds) { [weak self] layer, _ in
            let width = layer.bounds.width
            MainActor.assumeIsolated {
                guard let self, width > 0, width != self.observedWidth else { return }
                let isFirstLayout = self.observedWidth == 0
                self.observedWidth = width
                guard !isFirstLayout else { return }
                self.layoutPerformance?.finish(completed: false)
                self.layoutPerformance = ReaderPerformance(.rotation)
                self.beginRelayoutRestore()
                self.refitLines(delay: 600_000_000, afterRotation: true)
                self.measureRenderedPagination(delay: 350_000_000)
                self.remeasureLinkRects()
                self.hideInkUntilRepaginated()
                self.restoreAfterLineFit()
            }
        }
    }

    /// After a width or typography change the chapter repaginates (Readium
    /// may even reload the spread, hidden while it loads): the ink must not be
    /// drawn over no page, or by the old pagination over the new one. It
    /// comes back once the pages are measured again and the spread is shown.
    /// (The rotation and typography covers did this before task 0173.)
    func hideInkUntilRepaginated() {
        guard let view = inkLayerMount?.host.view else { return }
        view.isHidden = true
        inkRevealTask?.cancel()
        inkRevealTask = Task { @MainActor [weak self, weak view] in
            // A newer measurement replaces the one in flight; wait for it.
            var generation: Int?
            while let self, generation != self.inkPaginationGeneration, !Task.isCancelled {
                generation = self.inkPaginationGeneration
                await self.inkPaginationTask?.value
            }
            await self?.waitForSpreadShown()
            guard !Task.isCancelled else { return }
            view?.isHidden = false
        }
    }

    /// Starts a relayout restore: locations are not passed on until the
    /// anchor is back in the new layout. During an open's restore the open
    /// goes on (it still passes on the saved place, still covered).
    private func beginRelayoutRestore() {
        guard let navigator = boundNavigator,
              let target = restoreTarget ?? navigator.currentLocation ?? lastDeliveredLocation else { return }
        if restoreTarget == nil { isRelayoutRestore = true }
        restoreTarget = target
        restoreTask?.cancel()
        restoreTask = nil
    }

    /// Called for each location while a restore is pending; the first one
    /// (the chapter has rendered, Readium has placed the position) starts it.
    func restoreAfterLineFit() {
        guard restoreTask == nil, let navigator = boundNavigator, let target = restoreTarget else { return }
        // The fallback may have uncovered a chapter that was slow to load. A
        // relayout is never covered (task 0212): the page stays in view.
        if !isPageCovered, !isRelayoutRestore { coverPageUntilRestored(navigator) }
        restoreTask = Task { @MainActor [weak self, weak navigator] in
            // A later location restarts the fit, so wait for the newest one.
            // Task 0139: a fit whose pull went unanswered (a busy page, or a
            // page view Readium replaced) is pulled again while still covered.
            for attempt in 0..<3 {
                var generation: Int?
                while let self, generation != self.lineFitGeneration, !Task.isCancelled {
                    generation = self.lineFitGeneration
                    await self.lineFitTask?.value
                }
                guard let self, !Task.isCancelled, !self.lineFitLastRunMeasured, attempt < 2 else { break }
                ReaderOpenTrace.mark("lineFitRetry")
                self.refitLines()
            }
            ReaderOpenTrace.mark("lineFit")
            guard let navigator, !Task.isCancelled else { return }
            // An old position (no content anchor) is a progression of the
            // line-fitted layout it was saved in (task 0047): apply it once more
            // now that the fit is in. Readium then holds the text it lands on.
            // Readium refuses a move while it is still loading or moving, so
            // it is checked, and retried a few times (a one-off: the first
            // location reported from here on carries an anchor).
            if Self.isProgressionOnly(target, in: navigator), let progression = target.locations.progression {
                for _ in 0..<5 {
                    // Cancelled (the reader turned or jumped): no further move.
                    guard let self, !Task.isCancelled else { return }
                    let went = await self.goForRestore(to: target, in: navigator)
                    guard !Task.isCancelled else { return }
                    if went, await self.isShowing(progression: progression, in: navigator) { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled else { return }
            }
            // Task 0198: a rotation may have reloaded the spread (two-page
            // spreads on or off); the anchor can only be put back, and the
            // place read, once the new one is up.
            if self?.isRelayoutRestore == true {
                _ = await navigator.waitUntilCurrentSpreadShown()
                guard !Task.isCancelled else { return }
            }
            // The fit's inset relays the chapter out: once that settles, the
            // anchor's page is put back and checked (nil for fixed layout).
            let check = await navigator.settledContentAnchor()
            guard !Task.isCancelled else { return }
            ReaderOpenTrace.mark("stable")
            self?.layoutPerformance?.mark("stable")
            #if DEBUG
            if let check { self?.noteContentAnchor(check) }
            #endif
            ReaderOpenTrace.mark("matched")
            self?.layoutPerformance?.mark("matched")
            // An open passes on the position asked for, as before 0173.
            // Task 0198: a relayout passes on Readium's place now that the
            // anchor is back: the same text at the new layout's progression,
            // or where a turn still loading when the width changed landed.
            // Readium reports those while the page is covered (not passed on)
            // and does not repeat them. Computed afresh: `currentLocation`
            // may still be the pending place of a reload, from before a turn
            // that has just landed, or read before the anchor scroll above
            // reached Readium (see `refreshCurrentLocation`).
            var reached = target
            if self?.isRelayoutRestore == true {
                let location = await navigator.refreshCurrentLocation()
                guard !Task.isCancelled else { return }
                reached = location ?? target
            }
            self?.endRestore(reached: reached)
        }
    }

    /// The restore's move, kept in `restoreGo` while it runs: Readium refuses
    /// a turn or jump made during another move (it is `.jumping`), so those
    /// wait for it. Its own task: cancelling the restore does not cut it
    /// short, so the waiters always see it finish.
    private func goForRestore(
        to target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> Bool {
        let go = Task { @MainActor in
            await navigator.go(to: target, options: NavigatorGoOptions(animated: false))
        }
        restoreGo = go
        let went = await go.value
        if restoreGo == go { restoreGo = nil }
        return went
    }

    /// Whether the page on screen is the one Readium snaps `progression` to.
    private func isShowing(progression: Double, in navigator: EPUBNavigatorViewController) async -> Bool {
        let script = "[Math.round(Math.abs(window.scrollX) / window.innerWidth),"
            + " Math.round(document.scrollingElement.scrollWidth / window.innerWidth)]"
        guard case let .success(value) = await evaluate(script, in: navigator),
              let numbers = value as? [NSNumber], numbers.count == 2 else { return false }
        let page = numbers[0].intValue
        let count = max(1, numbers[1].intValue)
        // A reported progression is a page's exact start, hence the tolerance.
        let wanted = min(max(Int((progression * Double(count) + 0.002).rounded(.down)), 0), count - 1)
        return page == wanted
    }

    /// A paged, reflowable position Readium can only place by its progression.
    static func isProgressionOnly(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) -> Bool {
        navigator.publication.metadata.layout != .fixed && !navigator.presentation.scroll
            && ContentAnchor(locator: target) == nil && target.text.highlight == nil
            && target.locations.fragments.isEmpty && target.locations.progression != nil
    }

    /// Ends a restore without passing a position on: the reader moved first
    /// (Readium reports where to).
    func abandonRestore() {
        endRestore(reached: nil)
    }

    func endRestore(reached: ReadiumShared.Locator?) {
        guard restoreTarget != nil else { return }
        restoreTarget = nil
        isRelayoutRestore = false
        restoreTask?.cancel()
        restoreTask = nil
        let openingHref = hasRevealedPage ? nil : reached?.href.string
        if let reached { deliver(reached) }
        revealPageWithAnnotations(openingHref: openingHref)
    }

    /// Measures which page is up before uncovering it with its annotations.
    private func revealPageWithAnnotations(openingHref: String?) {
        measureRenderedPagination()
        Task { @MainActor [weak self] in
            // A newer measurement replaces the one in flight; wait for it.
            var generation: Int?
            while let self, generation != self.inkPaginationGeneration {
                generation = self.inkPaginationGeneration
                await self.inkPaginationTask?.value
            }
            await self?.waitForSpreadShown()
            if let openingHref { await self?.waitForOpenHighlights(in: openingHref) }
            if self?.restoreTarget == nil {
                self?.revealPage()
                self?.releaseNeighbourPreload()
            }
        }
    }

    /// Readium mounts its decoration group on animation frames after spread load.
    /// A quote that no longer resolves must still let the page open.
    private func waitForOpenHighlights(in href: String) async {
        guard highlightAdapter.hasDecorations(in: href), let navigator = boundNavigator else { return }
        let script = """
            (() => {
                const hasHighlights = doc =>
                    !!doc?.querySelector('[data-group="highlights"] [data-style="highlight"]');
                if (hasHighlights(document)) return true;
                const frames = document.querySelectorAll('iframe');
                return hasHighlights(frames[0]?.contentDocument) ||
                    hasHighlights(frames[1]?.contentDocument);
            })()
            """
        let deadline = ContinuousClock.now + .milliseconds(180)
        while isPageCovered, restoreTarget == nil, !Task.isCancelled, ContinuousClock.now < deadline {
            if case let .success(value) = await evaluate(script, in: navigator, limit: 50_000_000),
               value as? Bool == true {
                ReaderOpenTrace.mark("highlightsMounted")
                return
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Readium keeps a chapter's page transparent until it has finished loading
    /// it. Uncovering before then shows the ink over no page. Bounded: the
    /// cover's own fallback is not to be outwaited.
    func waitForSpreadShown() async {
        for _ in 0..<100 {
            guard !Task.isCancelled, let navigator = boundNavigator,
                  let webView = Self.onScreenWebView(in: navigator.view),
                  webView.scrollView.alpha < 0.01 else { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Readium also keeps the neighbouring chapters' web views, off screen.
    static func onScreenWebView(in root: UIView) -> WKWebView? {
        var pending = [root]
        while let view = pending.popLast() {
            if let webView = view as? WKWebView {
                let frame = webView.convert(webView.bounds, to: root)
                if frame.contains(CGPoint(x: root.bounds.midX, y: root.bounds.midY)) { return webView }
            } else {
                pending.append(contentsOf: view.subviews)
            }
        }
        return nil
    }
}
#endif
