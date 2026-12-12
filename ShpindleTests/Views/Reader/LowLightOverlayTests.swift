// Purpose: Task 0152 review r1 #5 — the full-screen EPUB image viewer dims its
// image and controls with the screen in the Dark theme, follows the level live,
// and still lets touches (close, zoom, pan) through.
//
// @coordinates-with: LowLightDimming.swift (LowLightOverlayView),
//   EPUBImageViewerController.swift

#if canImport(UIKit)
import Testing
import UIKit
@testable import Shpindle

@MainActor
@Suite("Low-light overlay in UIKit screens (task 0152 r1)", .serialized)
struct LowLightOverlayTests {

    /// Restores the shared level so other suites see the screen as it was.
    private func withLevel(_ level: Double, _ body: () async throws -> Void) async rethrows {
        let previous = ScreenBrightness.shared.level
        ScreenBrightness.shared.set(level)
        defer { ScreenBrightness.shared.set(previous) }
        try await body()
    }

    /// Polls (no sleep) until the overlay's alpha settles near `expected`.
    private func alpha(_ view: UIView, near expected: Double) async -> Double {
        for _ in 0..<200 {
            if abs(Double(view.alpha) - expected) < 0.002 { break }
            await Task.yield()
        }
        return Double(view.alpha)
    }

    @Test func overlayFollowsTheLevelLive() async {
        await withLevel(1) {
            let overlay = LowLightOverlayView(isActive: true)
            #expect(overlay.alpha == 0)
            #expect(!overlay.isUserInteractionEnabled)
            ScreenBrightness.shared.set(0)
            let dim = 1 - LowLight.minimumFactor
            #expect(abs(await alpha(overlay, near: dim) - dim) < 0.002)
            ScreenBrightness.shared.set(1)
            #expect(await alpha(overlay, near: 0) < 0.002)
        }
    }

    @Test func inactiveOverlayNeverDims() async {
        await withLevel(0) {
            #expect(LowLightOverlayView(isActive: false).alpha == 0)
        }
    }

    @Test func imageViewerIsDimmedInDarkThemeAndCloseStillWorks() async {
        await withLevel(0) {
            let image = EPUBViewerImage(
                content: .bitmap(UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in }),
                size: CGSize(width: 40, height: 40), label: nil)
            let viewer = EPUBImageViewerController(image: image, lowLight: true)
            viewer.loadViewIfNeeded()
            viewer.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            viewer.view.layoutIfNeeded()

            let overlay = viewer.view.subviews.last as? LowLightOverlayView
            #expect(overlay != nil, "the overlay is on top of the image and the close button")
            #expect(abs(Double(overlay?.alpha ?? 0) - (1 - LowLight.minimumFactor)) < 0.002)
            #expect(overlay?.frame == viewer.view.bounds)

            let close = viewer.view.subviews.first { $0.accessibilityIdentifier == "epubImageViewerClose" }
            let center = close.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: viewer.view) }
            let hit = center.flatMap { viewer.view.hitTest($0, with: nil) }
            #expect(hit === close, "the close button still gets the tap")
        }
    }

    @Test func imageViewerIsNotDimmedOutsideTheDarkTheme() async {
        await withLevel(0) {
            let image = EPUBViewerImage(
                content: .bitmap(UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in }),
                size: CGSize(width: 40, height: 40), label: nil)
            let viewer = EPUBImageViewerController(image: image)
            viewer.loadViewIfNeeded()
            #expect((viewer.view.subviews.last as? LowLightOverlayView)?.alpha == 0)
        }
    }
}
#endif
