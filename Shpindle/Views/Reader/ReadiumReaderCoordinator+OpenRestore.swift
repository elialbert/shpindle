// Confirm the saved position and whole-line viewport before uncovering the
// opening spread. Correct a stale inset once while the spread is still masked.
#if canImport(UIKit)
import Foundation
import WebKit
import ReadiumNavigator
import ReadiumShared

extension ReadiumReaderCoordinator {
    /// The page uncovered by `restoreOnOpen`, until Readium reports it.
    struct OpenedPage: Equatable {
        let href: String
        let page: Int
        let pageCount: Int

        func isReported(by locator: ReadiumShared.Locator) -> Bool {
            guard InkAnchorBuilder.normalizeHref(locator.href.string) == href,
                  let progression = locator.locations.progression else { return false }
            return Int((progression * Double(pageCount)).rounded()) == page
        }
    }

    func restoreOnOpen() {
        guard openProbeTask == nil, restoreTask == nil,
              let navigator = boundNavigator, let target = restoreTarget,
              // Only a paged, reflowable page can be proven by its progression.
              navigator.publication.metadata.layout != .fixed,
              !navigator.presentation.scroll,
              target.locations.progression != nil,
              target.text.highlight == nil, target.locations.fragments.isEmpty
        else { return }
        ReaderOpenTrace.performance?.mark("fastProbeStart")
        openProbeTask = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            if await self.restoreOpenFromBridge(target, in: navigator) { return }
            guard !Task.isCancelled else { return }
            // Readium makes its pages a moment after the view appears; until
            // then a script fails at once. One that is not answered is sent
            // again: its page view may have been replaced.
            for _ in 0..<500 {
                guard !Task.isCancelled else { return }
                if case .success = await self.evaluate("1", in: navigator) {
                    ReaderOpenTrace.performance?.mark("firstScript")
                    break
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            if await self.confirmOpenWithPulls(target, in: navigator) { return }
            if !Task.isCancelled { self.restoreSlowly() }
        }
    }

    private func confirmOpenWithPulls(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController,
        afterNudge: Bool = false
    ) async -> Bool {
        var nudged = afterNudge
        var held: OpenedPage?
        var heldInset: CGFloat?
        weak var heldWebView: WKWebView?
        let href = InkAnchorBuilder.normalizeHref(target.href.string)
        // Require two matching positions, and after a nudge require WebKit to
        // report the new viewport before either sample can count.
        for _ in 0..<8 {
            guard !Task.isCancelled, isPageCovered, restoreTarget == target,
                  !lineFitDelayPending else { return false }
            let generation = lineFitGeneration
            let inset = navigator.additionalSafeAreaInsets.bottom
            let height = nudged ? navigator.view.bounds.height - inset : nil
            let measured = await measureLineFit(of: navigator, expectedHeight: height)
            guard !Task.isCancelled, isPageCovered, lineFitGeneration == generation else { return false }
            guard case let .measured(fit) = measured else {
                // Task 0139: a stale pull (unanswered, or sent to a page view
                // Readium has since replaced) says nothing about the fit, before
                // a nudge as after one. Pull again rather than hand a page with
                // a stale fit to the slow restore, which can show it first.
                guard measured == .stale else { return false }
                held = nil
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            if needsLineFitUpdate(fit, in: navigator) {
                guard !nudged else { return false }
                nudgeLineFitOnOpen(fit, in: navigator)
                nudged = true
                held = nil
                continue
            }
            guard let webView = Self.pageWebView(in: navigator.view) else { return false }
            let metrics = await metricsHolding(target, in: navigator)
            guard !Task.isCancelled, isPageCovered, lineFitGeneration == generation,
                  Self.pageWebView(in: navigator.view) === webView,
                  navigator.additionalSafeAreaInsets.bottom == inset else { return false }
            let shown = metrics.map {
                OpenedPage(
                    href: href,
                    page: InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: $0),
                    pageCount: $0.pageCount)
            }
            if let shown, shown == held, inset == heldInset, webView === heldWebView {
                rememberOpenLineFit(fit)
                ReaderOpenTrace.performance?.mark("fastMatch")
                if nudged { ReaderOpenTrace.mark("fastRefitMatch") }
                ReaderOpenTrace.mark("matched")
                openedPage = shown
                endRestore(reached: target)
                return true
            }
            held = shown
            heldInset = inset
            heldWebView = webView
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func nudgeLineFitOnOpen(_ fit: CGFloat, in navigator: EPUBNavigatorViewController) {
        ReaderOpenTrace.mark("openLineFitNudge")
        applyLineFit(fit, to: navigator)
        navigator.view.layoutIfNeeded()
    }

    private func restoreOpenFromBridge(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> Bool {
        guard let progression = bridgeProgression(for: target, in: navigator) else { return false }
        let href = InkAnchorBuilder.normalizeHref(target.href.string)
        let generation = readerBridge.generation
        guard let early = await nextBridgeSample(
            in: navigator, href: href, generation: generation, timeout: .seconds(5), settled: true),
              restoreTarget == target else { return false }
        // A load can precede Readium's initial move. Check the settled
        // pagination again once Readium has shown the spread.
        await waitForSpreadShown(whileRestoring: target)
        guard !Task.isCancelled, restoreTarget == target, isPageCovered,
              (Self.pageWebView(in: navigator.view)?.scrollView.alpha ?? 0) >= 0.01,
              let sample = await nextBridgeSample(
                in: navigator, href: href, generation: generation, timeout: .zero, settled: true,
                matching: { $0.message.instance == early.message.instance })
        else { return false }
        guard !lineFitDelayPending, let fit = lineFit(of: sample, in: navigator) else { return false }
        if needsLineFitUpdate(fit, in: navigator) {
            nudgeLineFitOnOpen(fit, in: navigator)
            if await confirmOpenWithPulls(target, in: navigator, afterNudge: true) { return true }
            if !Task.isCancelled { restoreSlowly() }
            return true
        }
        guard ReadiumRestoreCheck.isReached(
            href: href, progression: progression, on: sample.page, viewWidth: sample.page.metrics.viewportWidth)
        else {
            restoreSlowly()
            return true
        }
        rememberOpenLineFit(fit)
        ReaderOpenTrace.performance?.mark("bridgeFastMatch")
        ReaderOpenTrace.mark("matched")
        endRestore(reached: target, measuredPage: sample.page)
        return true
    }

    /// The chapter has reported a location: it is there to be checked.
    func limitOpenProbe() {
        guard openProbeDeadline == nil else { return }
        openProbeDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.restoreSlowly()
        }
    }

    func cancelOpenProbe() {
        openProbeTask?.cancel()
        openProbeTask = nil
        openProbeDeadline?.cancel()
        openProbeDeadline = nil
    }

    private func restoreSlowly() {
        ReaderOpenTrace.performance?.mark("slowPath")
        cancelOpenProbe()
        refitLines()
        restoreAfterLineFit()
    }
}
#endif
