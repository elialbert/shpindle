// Purpose: Task 0007 — even out the top/bottom page margins. Paged Readium
// fills whole lines, so the leftover (< 1 line) lands under the last line.
// We measure the body line pitch + page height, then add half the leftover to
// the top and bottom insets so the text block is a whole number of lines.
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

    /// Measure the visible spread and, if the leftover changed, re-inset.
    func refitLines() {
        guard let navigator = boundNavigator else { return }
        let script = """
        (function(){var e=document.querySelector('p')||document.body;
        return [parseFloat(getComputedStyle(e).lineHeight), window.innerHeight];})()
        """
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard case let .success(value) = await navigator.evaluateJavaScript(script),
                  let pair = value as? [Double], pair.count == 2 else { return }
            let height = CGFloat(pair[1]) + 2 * self.lineFitExtra
            let extra = ReaderMarginInfo.lineFitExtra(viewportHeight: height, pitch: CGFloat(pair[0]))
            guard abs(extra - self.lineFitExtra) >= 0.5 else { return }
            self.lineFitExtra = extra
            // Spread views re-read the delegate inset when their safe area changes.
            navigator.additionalSafeAreaInsets = UIEdgeInsets(top: extra, left: 0, bottom: extra, right: 0)
        }
    }

    func observeRotationForLineFit() {
        guard rotationObserver == nil else { return }
        rotationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                self?.refitLines()
            }
        }
    }
}
#endif
