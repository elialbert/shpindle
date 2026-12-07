// Purpose: Task 0007 — even out the top/bottom page margins. Paged Readium
// fills whole lines, so the leftover (< 1 line) lands under the last line.
// We measure the body line pitch + page height, then add half the leftover to
// the top and bottom insets so the text block is a whole number of lines.
// Measurements are generation-tokened: a result is applied only if nothing
// changed (refit, applied inset, detach, navigator) since it started.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReaderMarginInfo.swift

#if canImport(UIKit)
import UIKit
import ReadiumNavigator

extension ReadiumReaderCoordinator {
    /// Readium's default reflowable insets plus the line-fit extra.
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        guard let view = (navigator as? UIViewController)?.view else { return nil }
        let safe = view.window?.safeAreaInsets ?? .zero
        let base = ReaderMarginInfo.contentInsets(
            isCompactHeight: view.traitCollection.verticalSizeClass == .compact,
            safeTop: safe.top, safeBottom: safe.bottom)
        return UIEdgeInsets(
            top: base.top + lineFitExtra, left: safe.left,
            bottom: base.bottom + lineFitExtra, right: safe.right)
    }

    /// Paragraph, else body; line-height may be null ("normal") so font size
    /// is reported for the 1.2x fallback. Never throws.
    private static let lineFitScript = """
    (function(){try{var e=document.querySelector('p')||document.body;
    if(!e){return null;}var cs=getComputedStyle(e);
    var lh=parseFloat(cs.lineHeight),fs=parseFloat(cs.fontSize);
    return [isFinite(lh)?lh:null,isFinite(fs)?fs:null,window.innerHeight];}catch(x){return null;}})()
    """

    /// Measure the visible spread and, if the leftover changed, re-inset.
    /// `delay` waits for repagination (rotation, font change) first.
    func refitLines(delay: UInt64 = 0) {
        guard let navigator = boundNavigator else { return }
        // An immediate refit (locationDidChange) must not pre-empt a pending
        // delayed one (rotation/prefs): it would measure before repagination.
        if delay == 0, lineFitDelayPending { return }
        lineFitTask?.cancel()
        lineFitDelayPending = delay > 0
        lineFitGeneration += 1
        let generation = lineFitGeneration
        let extraAtStart = lineFitExtra
        lineFitTask = Task { @MainActor [weak self, weak navigator] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let navigator, !Task.isCancelled, self?.lineFitGeneration == generation else { return }
            self?.lineFitDelayPending = false
            let result = await navigator.evaluateJavaScript(Self.lineFitScript)
            guard let self, !Task.isCancelled, self.lineFitGeneration == generation,
                  self.boundNavigator === navigator else { return }
            guard case let .success(value) = result,
                  let m = ReaderMarginInfo.decodeLineFitMeasurement(value) else {
                self.applyLineFit(0, to: navigator)  // unusable: clear the previous fit
                return
            }
            // innerHeight was measured under `extraAtStart`; add it back.
            let extra = ReaderMarginInfo.lineFitExtra(
                viewportHeight: m.height + 2 * extraAtStart, pitch: m.pitch,
                scale: navigator.view.window?.screen.scale ?? UIScreen.main.scale)
            // Exact compare (sub-pixel noise only): a stale nonzero inset when
            // the new fit is zero would cost a line. Stable: height is corrected
            // by `extraAtStart`, so re-measuring yields the same target.
            guard abs(extra - extraAtStart) > 0.001 else { return }
            self.applyLineFit(extra, to: navigator)
            self.measureRenderedPagination(delay: 150_000_000)
        }
    }

    /// Task 0023: measures actual rendered screen pages (`[pageCount, scrollX, vw, sw, path]`)
    /// from the active spine WebView so ink resolution tracks viewport pagination
    /// across page turns, rotations, and font changes (never raw publication positions).
    func measureRenderedPagination(forHref explicitHref: String? = nil, delay: UInt64 = 0) {
        guard let navigator = boundNavigator else { return }
        inkPaginationTask?.cancel()
        inkPaginationGeneration += 1
        let generation = inkPaginationGeneration
        let targetHref = explicitHref ?? lastRenderedHref
        inkPaginationTask = Task { @MainActor [weak self, weak navigator] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let navigator, !Task.isCancelled, self?.inkPaginationGeneration == generation else { return }
            // Task 0026: the probe returns the measurement plus the resource path.
            let result = await navigator.evaluateJavaScript(InkDisplayedPage.probeScript)
            guard let self, !Task.isCancelled, self.inkPaginationGeneration == generation,
                  self.boundNavigator === navigator else { return }
            var probed: Any?
            if case let .success(value) = result { probed = value }
            if self.showMeasuredDisplayedPage(fromProbeResult: probed) { return }
            let resolvedHref = targetHref ?? self.lastRenderedHref
            guard let href = resolvedHref, !href.isEmpty,
                  case let .success(value) = result,
                  let metrics = InkRenderedPageMetrics.decode(from: value) else {
                return
            }
            self.onRenderedPaginationChange?(href, metrics)
        }
    }

    private func applyLineFit(_ extra: CGFloat, to navigator: EPUBNavigatorViewController) {
        guard extra != lineFitExtra else { return }
        lineFitGeneration += 1  // drop any measurement taken under the old inset
        lineFitExtra = extra
        // Spread views re-read the delegate inset when their safe area changes.
        navigator.additionalSafeAreaInsets = UIEdgeInsets(top: extra, left: 0, bottom: extra, right: 0)
    }

    /// Teardown: cancel pending work and give the insets back.
    func resetLineFit() {
        lineFitTask?.cancel()
        lineFitTask = nil
        lineFitDelayPending = false
        lineFitGeneration += 1
        lineFitExtra = 0
        lastFitPreferences = nil
        boundNavigator?.additionalSafeAreaInsets = .zero
    }

    nonisolated static func requiresLayoutRefit(
        from previous: EPUBPreferences, to current: EPUBPreferences
    ) -> Bool {
        var layout = previous
        // Color and appearance preferences affect paint only.
        layout.textColor = current.textColor
        layout.backgroundColor = current.backgroundColor
        layout.theme = current.theme
        return layout != current
    }

    /// Refits when a submitted preference changes layout.
    func preferencesChanged(_ preferences: EPUBPreferences) {
        defer { lastFitPreferences = preferences }
        guard let last = lastFitPreferences,
              Self.requiresLayoutRefit(from: last, to: preferences) else { return }
        refitLines(delay: 600_000_000)
        measureRenderedPagination(delay: 350_000_000)
    }

    func observeRotationForLineFit() {
        guard rotationObserver == nil else { return }
        rotationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refitLines(delay: 600_000_000)
                self?.measureRenderedPagination(delay: 350_000_000)
            }
        }
    }
}
#endif
