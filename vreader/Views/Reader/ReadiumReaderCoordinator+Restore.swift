// Purpose: Land on the saved page when a book is reopened (task 0047).
// A position is saved from the line-fitted layout, but Readium applies
// `initialLocation` before the line fit exists: the page is taller, the
// chapter has fewer columns, and the position rounds down to the page before.
// So the position is applied again once the first fit has settled. Locations
// are held back until then, so a close in between keeps the saved position.
// Task 0050: the page and its ink stay covered until then too, so the earlier
// layouts are never seen.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReadiumReaderCoordinator+LineFit.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import ReadiumShared
import QuartzCore

extension ReadiumReaderCoordinator {
    /// Masks the navigator, leaving the reader's own background showing. A
    /// mask, unlike `alpha` or `isHidden`, still lets taps and swipes through.
    func coverPageUntilRestored(_ navigator: EPUBNavigatorViewController) {
        navigator.view.layer.mask = CALayer()
        revealFallbackTask = Task { @MainActor [weak self] in
            // A chapter that never reports a location must not stay blank.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.revealPage()
        }
    }

    func revealPage() {
        revealFallbackTask?.cancel()
        revealFallbackTask = nil
        boundNavigator?.view.layer.mask = nil
    }

    /// Called for each location while a restore is pending; the first one
    /// (the chapter has rendered) starts it.
    func restoreAfterLineFit() {
        guard restoreTask == nil, let navigator = boundNavigator, let target = restoreTarget else { return }
        restoreTask = Task { @MainActor [weak self, weak navigator] in
            // A later location restarts the fit, so wait for the newest one.
            var generation: Int?
            while let self, generation != self.lineFitGeneration, !Task.isCancelled {
                generation = self.lineFitGeneration
                await self.lineFitTask?.value
            }
            if let navigator { await Self.waitForStableLayout(of: navigator) }
            guard let navigator, !Task.isCancelled else { return }
            _ = await navigator.go(to: target, options: NavigatorGoOptions(animated: false))
            // Readium reports a move after a 300 ms debounce.
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.finishRestore()
        }
    }

    /// Ends a pending restore and passes on where the reader is. Also called
    /// when the reader moves first: they must not be pulled back.
    func finishRestore() {
        guard restoreTarget != nil else { return }
        restoreTarget = nil
        restoreTask?.cancel()
        restoreTask = nil
        if let heldLocation { deliver(heldLocation) }
        heldLocation = nil
        revealPageWithItsInk()
    }

    /// Measures which page is up, then uncovers it, so ink appears with it.
    private func revealPageWithItsInk() {
        measureRenderedPagination()
        Task { @MainActor [weak self] in
            // A newer measurement replaces the one in flight; wait for it.
            var generation: Int?
            while let self, generation != self.inkPaginationGeneration {
                generation = self.inkPaginationGeneration
                await self.inkPaginationTask?.value
            }
            self?.revealPage()
        }
    }

    /// The web view repaginates some frames after an inset change.
    private static func waitForStableLayout(of navigator: EPUBNavigatorViewController) async {
        var last = ""
        var unchanged = 0
        for _ in 0..<30 where unchanged < 3 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let result = await navigator.evaluateJavaScript(
                "window.innerHeight+':'+document.scrollingElement.scrollWidth")
            guard case let .success(value) = result, let size = value as? String else { continue }
            unchanged = size == last ? unchanged + 1 : 0
            last = size
        }
    }
}
#endif
