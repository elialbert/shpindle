// Purpose: Uncover the saved page on open as soon as it is provably right
// (task 0058). The line fit of the last session is put in place before the
// first layout (`+LineFit`), so Readium's `initialLocation` already lands in
// the final layout. When the chapter reports itself loaded, one measurement
// proves it: the fit is unchanged and the screen holds the target. Anything
// else falls back to the slow restore (`+Restore`).
//
// Key decisions:
// - Starts at attach and waits on the script itself, not on location callbacks
//   (how many arrive before the page shows varies): `evaluateJavaScript`
//   returns only once the chapter has loaded and been moved to
//   `initialLocation`.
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
    struct OpenedPage {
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
        guard restoreTask == nil, let navigator = boundNavigator, let target = restoreTarget,
              // Only a paged, reflowable page can be proven by its progression.
              navigator.publication.metadata.layout != .fixed,
              !navigator.presentation.scroll,
              target.locations.progression != nil,
              target.text.highlight == nil, target.locations.fragments.isEmpty
        else { return }
        // The fit the first layout is made with.
        let seeded = lineFitExtra
        restoreTask = Task { @MainActor [weak self, weak navigator] in
            // Readium makes its pages a moment after the view appears; until
            // then a script fails at once.
            for _ in 0..<500 {
                guard let navigator, !Task.isCancelled else { return }
                if case .success = await navigator.evaluateJavaScript("1") { break }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            guard let self, let navigator, !Task.isCancelled else { return }
            let fit = await self.measureLineFit(of: navigator)
            // A refit may have applied another one meanwhile; the chapter is
            // then still laid out for the old one and about to move.
            if let fit, abs(fit - seeded) <= 0.001, self.lineFitExtra == seeded,
               let metrics = await Self.metricsHolding(target, in: navigator),
               !Task.isCancelled {
                ReaderOpenTrace.mark("matched")
                self.openedPage = OpenedPage(
                    href: InkAnchorBuilder.normalizeHref(target.href.string),
                    page: InkRenderedPagePagination.currentPageIndex(
                        locatorProgression: nil, metrics: metrics),
                    pageCount: metrics.pageCount)
                self.endRestore(reached: target)
                return
            }
            guard !Task.isCancelled else { return }
            // No fit from last time, or it no longer applies.
            self.restoreTask = nil
            self.refitLines()
            self.restoreAfterLineFit()
        }
    }
}
#endif
