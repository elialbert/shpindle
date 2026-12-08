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
// position.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReadiumReaderCoordinator+LineFit.swift,
//   ReadiumRestoreCheck.swift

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
        revealFallbackTask?.cancel()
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
        guard let navigator = boundNavigator,
              let target = restoreTarget ?? lastDeliveredLocation else { return }
        restoreTarget = target
        restoreTask?.cancel()
        restoreTask = nil
        coverPageUntilRestored(navigator)
        refitLines(delay: 600_000_000)
        restoreAfterLineFit()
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
            // Several matches in a row: while loading a chapter, Readium
            // scrolls it once more after it first appears.
            var matches = 0
            var misses = 0
            while matches < 5 {
                guard let navigator, !Task.isCancelled else { return }
                if matches == 0, misses % 10 == 0 {
                    _ = await navigator.go(to: target, options: NavigatorGoOptions(animated: false))
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
                if await Self.isShowing(target, in: navigator) {
                    matches += 1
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
            self?.endRestore(reached: target)
        }
    }

    private static func isShowing(
        _ target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController
    ) async -> Bool {
        let result = await navigator.evaluateJavaScript(InkDisplayedPage.probeScript)
        guard case let .success(value) = result,
              let page = InkDisplayedPage.decode(
                from: value, readingOrderHrefs: navigator.publication.readingOrder.map(\.href))
        else { return false }
        let byProgression = !navigator.presentation.scroll
            && target.text.highlight == nil && target.locations.fragments.isEmpty
        return ReadiumRestoreCheck.isReached(
            href: InkAnchorBuilder.normalizeHref(target.href.string),
            progression: byProgression ? target.locations.progression : nil,
            on: page, viewWidth: navigator.view.bounds.width)
    }

    /// Ends a restore without passing a position on: the reader moved first
    /// (Readium reports where to), or the target never came up.
    func abandonRestore() {
        endRestore(reached: nil)
    }

    private func endRestore(reached: ReadiumShared.Locator?) {
        guard restoreTarget != nil else { return }
        restoreTarget = nil
        restoreTask?.cancel()
        restoreTask = nil
        // The target itself, not the page's start: rotations must not creep.
        if let reached { deliver(reached) }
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
            // Unless a rotation has covered it again meanwhile.
            if self?.restoreTarget == nil { self?.revealPage() }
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
