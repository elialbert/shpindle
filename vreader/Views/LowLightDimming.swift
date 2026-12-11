// Purpose: Task 0152 — live screen brightness for the whole app, and the two
// SwiftUI dimmers every non-EPUB surface uses to follow `LowLight.factor`.
//
// Key decisions:
// - One observable source (`ScreenBrightness.shared`). It refreshes on
//   `UIScreen.brightnessDidChangeNotification`, on return to the foreground,
//   and whenever the edge gesture writes a level (the write is the source of
//   truth there; iOS does not reliably post the notification for app writes).
// - Reads go through `EdgeBrightnessScreen.level`, so the DEBUG
//   `EDGE_BRIGHTNESS_FAKE` value drives tests and screenshots on the simulator.
// - `.overlay`: a black layer at `1 - factor` (c * factor) over large surfaces
//   (library, sheets, PDF pages). One blended layer; scrolling stays cheap.
// - `.multiply`: `colorMultiply` for small chrome drawn over the page (bars,
//   popovers, the edge bar), where a rectangle overlay would darken the page
//   around a rounded shape.
//
// @coordinates-with: LowLight.swift, EdgeBrightnessGesture.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

@MainActor @Observable
final class ScreenBrightness {
    static let shared = ScreenBrightness()

    /// 0...1, the level now in force.
    private(set) var level: Double

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        level = LowLight.clampedBrightness(EdgeBrightnessScreen.level)
        let center = NotificationCenter.default
        for name in [UIScreen.brightnessDidChangeNotification, UIApplication.willEnterForegroundNotification,
                     UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ScreenBrightness.shared.refresh() }
            })
        }
    }

    /// Re-reads the screen.
    func refresh() { set(EdgeBrightnessScreen.level) }

    /// Records a level just written to the screen (edge gesture).
    func set(_ newLevel: Double) {
        let clamped = LowLight.clampedBrightness(newLevel)
        if level != clamped { level = clamped }
    }
}

enum LowLightDimmingMode {
    case overlay
    case multiply
}

private struct LowLightDimmingModifier: ViewModifier {
    let mode: LowLightDimmingMode
    /// nil: follow the environment's dark appearance (library, settings).
    let isActive: Bool?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let active = isActive ?? (colorScheme == .dark)
        let factor = LowLight.factor(isActive: active, screenBrightness: ScreenBrightness.shared.level)
        switch mode {
        case .overlay:
            content.overlay {
                Color.black
                    .opacity(LowLight.overlayOpacity(factor: factor))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        case .multiply:
            content.colorMultiply(Color(.sRGB, white: factor, opacity: 1))
        }
    }
}

extension View {
    /// Dims this view by the low-light rule. `isActive` nil follows the dark
    /// appearance; pass the reader theme's `supportsLowLight` in the reader.
    func lowLightDimmed(_ mode: LowLightDimmingMode, isActive: Bool? = nil) -> some View {
        modifier(LowLightDimmingModifier(mode: mode, isActive: isActive))
    }
}
#endif
