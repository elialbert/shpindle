// Purpose: Land on the saved page when a book is reopened (task 0047).
// A position is saved from the line-fitted layout, but Readium applies
// `initialLocation` before the line fit exists: the page is taller, the
// chapter has fewer columns, and the position rounds down to the page before.
// So the position is applied again once the first fit has settled.
// Task 0050: the page and its ink stay covered until then too, so the earlier
// layouts are never seen.
// Task 0056: the same happens when the width changes (rotation): Readium
// reloads from its own idea of the position, which can be a chapter start
// reported while it was loading. Readium's locations are ignored until the
// screen is seen to hold the target, so a close in between keeps the saved
// position. Fixed-layout pages cannot be probed, so there a successful
// `go(to:)` is the proof.
// Page turns are ignored while the cover is up. Only the app's own turns and
// jumps end a restore early: Readium's keyboard and VoiceOver moves are pulled
// back.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReadiumReaderCoordinator+LineFit.swift,
//   ReadiumRestoreCheck.swift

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
        revealFallbackAwaitsStall = false
        revealFallbackTask = Task { @MainActor [weak self, delay = revealFallbackDelay] in
            // A chapter that never loads must not stay blank.
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            // A restore under way ends itself, reached or given up. Uncovering
            // under it shows the pages it has yet to leave (task 0058). One
            // whose scripts go unanswered, twice running, is not getting
            // anywhere; a single late answer is only a busy device.
            if self?.restoreTask != nil, (self?.unansweredScripts ?? 0) < 2 {
                // Task 0109: not judged once, now. On a busy device the
                // restore may have only just started; its second unanswered
                // script ends this wait (`unansweredScripts`).
                self?.revealFallbackAwaitsStall = true
                // Last resort: a move that never returns.
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                guard !Task.isCancelled else { return }
            }
            self?.revealFromFallback()
        }
    }

    func revealFromFallback() {
        ReaderOpenTrace.mark("restoreFallback")
        layoutPerformance?.mark("restoreFallback")
        revealPage()
    }

    var isPageCovered: Bool { boundNavigator?.view.layer.mask != nil }

    func revealPage() {
        hasRevealedPage = true
        revealFallbackTask?.cancel()
        revealFallbackTask = nil
        revealFallbackAwaitsStall = false
        boundNavigator?.view.layer.mask = nil
        ReaderOpenTrace.mark("reveal")
        #if DEBUG
        reopenDiagnosticsRevealed()
        #endif
        snapshotModel?.dismiss()
        ReaderOpenTrace.end()
        if let trace = layoutPerformance {
            layoutPerformance = nil
            trace.mark("reveal")
            trace.finish()
        }
    }

    /// Goes back to the last position passed on once Readium has laid the
    /// chapter out for the new width.
    func restoreOnWidthChange(of navigator: EPUBNavigatorViewController) {
        observedWidth = navigator.view.bounds.width
        widthObservation = navigator.view.layer.observe(\.bounds) { [weak self] layer, _ in
            let width = layer.bounds.width
            MainActor.assumeIsolated {
                guard let self, width > 0, width != self.observedWidth else { return }
                let isFirstLayout = self.observedWidth == 0
                self.observedWidth = width
                if !isFirstLayout { self.restoreAfterRelayout() }
            }
        }
    }

    private func restoreAfterRelayout() {
        restoreAfterReflow(afterRotation: true)
    }

    /// Covers the page and goes back to the last position passed on once the
    /// chapter has reflowed: for a new width, or for new typography (task
    /// 0083). Readium applies typography as CSS only, which leaves the web
    /// view on the same column, so the same page number but an earlier or
    /// later place in the text, and reports that place as a new location.
    /// Until the restore ends, locations are not passed on (or saved), and
    /// repeated changes keep going back to the same place.
    func restoreAfterReflow(afterRotation: Bool) {
        openedPage = nil
        cancelOpenProbe()
        guard let navigator = boundNavigator,
              let target = restoreTarget ?? lastDeliveredLocation else { return }
        if afterRotation {
            layoutPerformance?.finish(completed: false)
            layoutPerformance = ReaderPerformance(.rotation)
        }
        restoreTarget = target
        restoreTask?.cancel()
        restoreTask = nil
        coverPageUntilRestored(navigator)
        refitLines(delay: 600_000_000, afterRotation: afterRotation, afterPreferences: !afterRotation)
        restoreAfterLineFit()
    }

    /// Called for each location while a restore is pending; the first one
    /// (the chapter has rendered) starts it, once the check on open is over.
    func restoreAfterLineFit() {
        guard restoreTask == nil, let navigator = boundNavigator, let target = restoreTarget else { return }
        if openProbeTask != nil { return limitOpenProbe() }
        // The fallback may have uncovered a chapter that was slow to load.
        if !isPageCovered { coverPageUntilRestored(navigator) }
        restoreTask = Task { @MainActor [weak self, weak navigator] in
            // A later location restarts the fit, so wait for the newest one.
            var generation: Int?
            while let self, generation != self.lineFitGeneration, !Task.isCancelled {
                generation = self.lineFitGeneration
                await self.lineFitTask?.value
            }
            ReaderOpenTrace.mark("lineFit")
            if let navigator { await self?.waitForStableLayout(of: navigator, target: target) }
            guard !Task.isCancelled else { return }
            ReaderOpenTrace.mark("stable")
            self?.layoutPerformance?.mark("stable")
            if navigator?.publication.metadata.layout == .fixed {
                await self?.restoreFixedLayout(to: target)
                return
            }
            if let navigator, await self?.restoreFromBridge(target, in: navigator) == true { return }
            // Several matches on one page in a row: while loading a chapter,
            // Readium scrolls it once more after it first appears.
            var page: Int?
            var matches = 0
            var misses = 0
            while matches < 5 {
                guard let navigator, !Task.isCancelled else { return }
                if matches == 0, misses % 10 == 0 {
                    _ = await self?.goForRestore(to: target, in: navigator)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
                if let shown = await self?.pageHolding(target, in: navigator) {
                    matches = shown == page ? matches + 1 : 1
                    page = shown
                } else {
                    matches = 0
                    misses += 1
                }
                // About half a minute: stop pulling the page back, and pass
                // nothing on.
                if misses >= 300, !Task.isCancelled {
                    self?.abandonRestore()
                    return
                }
            }
            guard !Task.isCancelled else { return }
            ReaderOpenTrace.mark("matched")
            self?.layoutPerformance?.mark("matched")
            self?.endRestore(reached: target)
        }
    }

    private func restoreFromBridge(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> Bool {
        guard !Task.isCancelled, bridgeAvailable(in: navigator),
              let progression = bridgeProgression(for: target, in: navigator) else { return false }
        let href = InkAnchorBuilder.normalizeHref(target.href.string)
        // A successful move can be a no-op; the previous settle event remains
        // usable if a fresh sample confirms the pagination did not change.
        guard await goForRestore(to: target, in: navigator), !Task.isCancelled,
              let generation = bumpBridgeGeneration(),
              let sample = await nextBridgeSample(
                in: navigator, href: href, generation: generation, timeout: .milliseconds(650), settled: true,
                matching: { ReadiumRestoreCheck.isReached(
                    href: href, progression: progression, on: $0.page, viewWidth: $0.page.metrics.viewportWidth)
                }),
              restoreTarget == target else { return false }
        ReaderOpenTrace.mark("matched")
        layoutPerformance?.mark("matched")
        endRestore(reached: target, measuredPage: sample.page)
        return true
    }

    private func restoreFixedLayout(to target: ReadiumShared.Locator) async {
        // Readium refuses while it is still loading or moving.
        for _ in 0..<300 {
            guard let navigator = boundNavigator, !Task.isCancelled else { return }
            let went = await goForRestore(to: target, in: navigator)
            // The same pause as after any move, for the page to be drawn.
            try? await Task.sleep(nanoseconds: went ? 500_000_000 : 100_000_000)
            guard !Task.isCancelled else { return }
            if went { return endRestore(reached: target) }
        }
        abandonRestore()
    }

    /// Kept in `restoreGo` while it runs: Readium refuses a turn or jump made
    /// during another one, so those wait for this.
    private func goForRestore(
        to target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> Bool {
        let trace = ReaderOpenTrace.performance ?? layoutPerformance
        let started = trace?.elapsedMs
        trace?.mark("restoreGoStart")
        bumpBridgeGeneration()
        let go = Task { @MainActor in
            await navigator.go(to: target, options: NavigatorGoOptions(animated: false))
        }
        restoreGo = go
        let went = await go.value
        if let trace, let started { trace.accumulate("restoreGoWall", ms: trace.elapsedMs - started) }
        if restoreGo == go { restoreGo = nil }
        return went
    }

    /// The page on screen, if it holds `target`.
    private func pageHolding(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> Int? {
        await metricsHolding(target, in: navigator).map {
            InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: $0)
        }
    }

    /// The pagination on screen, if the page there holds `target`.
    func metricsHolding(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> InkRenderedPageMetrics? {
        let result = await evaluate(InkDisplayedPage.probeScript, in: navigator)
        guard case let .success(value) = result,
              let page = InkDisplayedPage.decode(
                from: value, readingOrderHrefs: navigator.publication.readingOrder.map(\.href))
        else { return nil }
        let byProgression = !navigator.presentation.scroll
            && target.text.highlight == nil && target.locations.fragments.isEmpty
        // The web view's own width: Readium may not give it all of ours.
        let width = Self.onScreenWebView(in: navigator.view)?.bounds.width ?? navigator.view.bounds.width
        guard ReadiumRestoreCheck.isReached(
            href: InkAnchorBuilder.normalizeHref(target.href.string),
            progression: byProgression ? target.locations.progression : nil,
            on: page, viewWidth: width)
        else { return nil }
        return page.metrics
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

    /// Ends a restore without passing a position on: the reader moved first
    /// (Readium reports where to), or the target never came up.
    /// A turn or jump must then wait for `restoreGo`.
    func abandonRestore() {
        endRestore(reached: nil)
    }

    func endRestore(reached: ReadiumShared.Locator?, measuredPage: InkDisplayedPage? = nil) {
        guard restoreTarget != nil else { return }
        restoreTarget = nil
        cancelOpenProbe()
        restoreTask?.cancel()
        restoreTask = nil
        // A bridge confirmation can precede a location callback for the
        // page's start. Preserve the original progression through that callback.
        if let measuredPage {
            openedPage = OpenedPage(
                href: measuredPage.href,
                page: InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: measuredPage.metrics),
                pageCount: measuredPage.metrics.pageCount)
        }
        let openingHref = hasRevealedPage ? nil : reached?.href.string
        if let reached { deliver(reached) }
        revealPageWithAnnotations(measuredPage: measuredPage, openingHref: openingHref)
    }

    /// Measures which page is up before uncovering it with its annotations.
    private func revealPageWithAnnotations(measuredPage: InkDisplayedPage?, openingHref: String?) {
        if let measuredPage {
            inkPaginationTask?.cancel()
            inkPaginationTask = nil
            inkPaginationGeneration += 1
            addInkLayerViewIfNeeded()
            if let mount = inkLayerMount {
                show(measuredPage, in: mount)
            } else {
                onRenderedPaginationChange?(measuredPage.href, measuredPage.metrics)
            }
        } else {
            measureRenderedPagination()
        }
        Task { @MainActor [weak self] in
            // A newer measurement replaces the one in flight; wait for it.
            var generation: Int?
            while let self, generation != self.inkPaginationGeneration {
                generation = self.inkPaginationGeneration
                await self.inkPaginationTask?.value
            }
            await self?.waitForSpreadShown()
            if let openingHref { await self?.waitForOpenHighlights(in: openingHref) }
            // Unless a rotation has covered it again meanwhile.
            if self?.restoreTarget == nil { self?.revealPage() }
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
    /// it, which can be after its scripts already place it at the target.
    /// Uncovering before then shows the ink over no page. Bounded: the cover's
    /// own fallback is not to be outwaited.
    func waitForSpreadShown(whileRestoring target: ReadiumShared.Locator? = nil) async {
        for _ in 0..<100 {
            guard !Task.isCancelled, restoreTarget == target, let navigator = boundNavigator,
                  let webView = Self.onScreenWebView(in: navigator.view),
                  webView.scrollView.alpha < 0.01 else { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The web view repaginates some frames after an inset change.
    private func waitForStableLayout(of navigator: EPUBNavigatorViewController, target: ReadiumShared.Locator) async {
        if bridgeProgression(for: target, in: navigator) != nil,
           await nextBridgeSample(
               in: navigator, href: InkAnchorBuilder.normalizeHref(target.href.string),
               generation: readerBridge.generation, timeout: .milliseconds(450), settled: true) != nil {
            return
        }
        var last = ""
        var unchanged = 0
        for _ in 0..<30 where unchanged < 3 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let result = await evaluate(
                "window.innerHeight+':'+document.scrollingElement.scrollWidth", in: navigator)
            guard case let .success(value) = result, let size = value as? String else { continue }
            unchanged = size == last ? unchanged + 1 : 0
            last = size
        }
    }
}
#endif
