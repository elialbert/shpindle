// Purpose: Task 0077 — the key a last-page picture is stored and found under.
//
// @coordinates-with: OpenSnapshotStore.swift, OpenSnapshotModel.swift

#if canImport(UIKit)
import SwiftUI
import UIKit
import ReadiumShared

extension ReadiumEPUBHost {
    func snapshotKey(for locator: ReadiumShared.Locator, size: CGSize) -> OpenSnapshotKey? {
        guard let progression = locator.locations.progression else { return nil }
        let typography = settingsStore.typography
        return OpenSnapshotKey(
            book: fingerprint.canonicalKey,
            href: InkAnchorBuilder.normalizeHref(locator.href.string),
            progression: progression,
            theme: settingsStore.theme.rawValue,
            fontFamily: String(describing: typography.fontFamily),
            fontSize: Double(typography.fontSize),
            lineSpacing: Double(typography.lineSpacing),
            cjkSpacing: typography.cjkSpacing,
            size: size,
            scale: UIScreen.main.scale,
            sizeClass: horizontalSizeClass == .regular ? 2 : (horizontalSizeClass == .compact ? 1 : 0),
            customBackground: shouldRenderTransparentBackground,
            textBrightnessOffset: settingsStore.epubTextBrightnessOffset,
            lowLightFactor: LowLight.factor(
                isActive: settingsStore.theme.supportsLowLight, screenBrightness: screenBrightness))
    }

    /// The book could not be opened: no page will ever replace the picture.
    var openFailed: Bool {
        if case .failed = viewModel?.state { return true }
        return false
    }

    /// Keeps a picture of the page being left, for the next open.
    func captureOpenSnapshot() {
        // Task 0247: a visited page is not the place the next open shows.
        guard viewModel?.isVisiting != true, let locator = lastKnownReadiumLocator,
              let key = snapshotKey(for: locator, size: snapshotModel.size) else { return }
        snapshotModel.captureNow(key: key)
    }
}
#endif
