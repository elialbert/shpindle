// The saved line fit lets Readium land in the final layout on open. Confirm
// the current spread's fit and progression before uncovering it. A timeout
// falls back to the two matching pulls used when the bridge is disabled.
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
        // The fit the first layout is made with.
        let seeded = lineFitExtra
        ReaderOpenTrace.performance?.mark("fastProbeStart")
        openProbeTask = Task { @MainActor [weak self, weak navigator] in
            if let navigator, await self?.restoreOpenFromBridge(target, seeded: seeded, in: navigator) == true {
                return
            }
            guard !Task.isCancelled else { return }
            // Readium makes its pages a moment after the view appears; until
            // then a script fails at once. One that is not answered is sent
            // again: its page view may have been replaced.
            for _ in 0..<500 {
                guard let self, let navigator, !Task.isCancelled else { return }
                if case .success = await self.evaluate("1", in: navigator) {
                    ReaderOpenTrace.performance?.mark("firstScript")
                    break
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            var held: OpenedPage?
            var heldInset: CGFloat?
            // Long enough to outlast Readium's settling.
            for _ in 0..<8 {
                guard let self, let navigator, !Task.isCancelled else { return }
                guard let fit = await self.measureLineFit(of: navigator),
                      abs(fit - seeded) <= 0.001 else { break }
                let metrics = await self.metricsHolding(target, in: navigator)
                guard !Task.isCancelled else { return }
                // A refit may have applied another fit meanwhile; the chapter
                // is then still laid out for the old one and about to move.
                guard self.lineFitExtra == seeded else { break }
                // The same fit can still call for another inset, by under a
                // point, once the page has its real height (task 0060). Until
                // a refit has applied it, the chapter is about to move.
                let inset = navigator.additionalSafeAreaInsets.bottom
                let isInsetCurrent = abs(inset - self.bottomInset(for: seeded)) <= 0.001
                let shown = !isInsetCurrent ? nil : metrics.map {
                    OpenedPage(
                        href: InkAnchorBuilder.normalizeHref(target.href.string),
                        page: InkRenderedPagePagination.currentPageIndex(
                            locatorProgression: nil, metrics: $0),
                        pageCount: $0.pageCount)
                }
                if let shown, shown == held, inset == heldInset {
                    ReaderOpenTrace.performance?.mark("fastMatch")
                    ReaderOpenTrace.mark("matched")
                    self.openedPage = shown
                    self.endRestore(reached: target)
                    return
                }
                held = shown
                heldInset = inset
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled else { return }
            // No fit from last time, or it no longer applies.
            self?.restoreSlowly()
        }
    }

    private func restoreOpenFromBridge(
        _ target: ReadiumShared.Locator, seeded: CGFloat, in navigator: EPUBNavigatorViewController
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
        guard restoreTarget == target,
              (Self.pageWebView(in: navigator.view)?.scrollView.alpha ?? 0) >= 0.01,
              let sample = await nextBridgeSample(
                in: navigator, href: href, generation: generation, timeout: .zero, settled: true,
                matching: { $0.message.instance == early.message.instance })
        else { return false }
        guard lineFitExtra == seeded, let fit = lineFit(of: sample, in: navigator),
              abs(fit - seeded) <= 0.001,
              abs(navigator.additionalSafeAreaInsets.bottom - bottomInset(for: seeded)) <= 0.001,
              ReadiumRestoreCheck.isReached(
                href: href, progression: progression, on: sample.page, viewWidth: sample.page.metrics.viewportWidth)
        else {
            restoreSlowly()
            return true
        }
        let metrics = sample.page.metrics
        openedPage = OpenedPage(
            href: href, page: InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: metrics),
            pageCount: metrics.pageCount)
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
