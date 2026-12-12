// Purpose: Task 0077 — takes the picture of the page that is shown on the
// next open (see OpenSnapshotModel). Never takes one of a covered, loading or
// modally covered page.
//
// @coordinates-with: OpenSnapshotModel.swift, OpenSnapshotStore.swift

#if canImport(UIKit)
import UIKit
import ReadiumNavigator

extension ReadiumReaderCoordinator {
    /// A text selection is active on the page.
    var hasActiveSelection: Bool {
        (boundNavigator as? SelectableNavigator)?.currentSelection != nil
    }

    func captureOpenSnapshot() -> (image: UIImage, size: CGSize)? {
        guard let navigator = boundNavigator, !isPageCovered, restoreTarget == nil,
              !transparentBackground, !isDrawModeActive, !hasActiveSelection,
              let window = navigator.view.window,
              navigator.view.bounds.width > 0, navigator.view.bounds.height > 0,
              // A settings or other sheet over the page would be in the picture.
              window.rootViewController?.presentedViewController == nil,
              navigator.presentedViewController == nil,
              let webView = Self.onScreenWebView(in: navigator.view),
              webView.scrollView.alpha >= 0.99 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(window.screen.scale, 2)
        format.opaque = true
        let bounds = navigator.view.bounds
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            navigator.view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        return (image, bounds.size)
    }
}
#endif
