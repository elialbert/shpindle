// Purpose: Uncover the saved page on open as soon as it is provably right
// (task 0058). The line fit of the last session is put in place before the
// first layout (`+LineFit`), so Readium's `initialLocation` already lands in
// the final layout. Two matching looks prove it: the fit and its inset are
// unchanged and the screen holds the target. Anything else falls back to the
// slow restore (`+Restore`).
//
// Key decisions:
// - Starts at attach and waits on a script, not on location callbacks (how
//   many arrive before the page shows varies). A script sent while the chapter
//   is loading answers once Readium has moved it to `initialLocation`, but one
//   sent after the load can answer during Readium's 0.5 s of settling, before
//   that move. So one look is not proof.
// - It is not `restoreTask`: until the slow restore starts, the cover's
//   fallback still applies. Once the chapter reports a location it has 1.5 s.
// - A location for the opened page can still arrive after the uncover. It is
//   the page's start, not the saved spot, so it is not passed on (task 0056:
//   positions must not creep).
//
// @coordinates-with: ReadiumReaderCoordinator+Restore.swift,
//   ReadiumReaderCoordinator+LineFit.swift

#if canImport(UIKit)
import Foundation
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
