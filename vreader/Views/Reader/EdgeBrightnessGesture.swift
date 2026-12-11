import SwiftUI
import UIKit

/// Task 0134: hold on the right edge of the page, then slide up/down to change
/// screen brightness. Pure rules live here so they can be unit tested.
enum EdgeBrightnessGesture {
    /// How long the finger must rest in the zone before the gesture arms.
    /// Tunable (0.5-1.0 s); a quick brush or page-turn swipe never reaches it.
    static let holdDuration: TimeInterval = 0.6
    /// Movement allowed during the hold; more than this and it is a swipe.
    static let allowableMovement: CGFloat = 10
    /// UserDefaults key for the Settings > Reading toggle (default on).
    static let enabledKey = "readerBrightnessGestureEnabled"
    /// The bar lingers this long after release.
    static var fadeOutDelay: TimeInterval {
        #if DEBUG
        if let v = ProcessInfo.processInfo.environment["EDGE_BRIGHTNESS_FADE_SECONDS"],
           let d = TimeInterval(v), d > 0, d < 60 { return d }
        #endif
        return 1.0
    }

    static func zoneWidth(containerWidth: CGFloat) -> CGFloat {
        max(44, containerWidth * 0.12)
    }

    /// True when `x` is inside the right-edge strip (inside the right safe area).
    static func zoneContains(x: CGFloat, containerWidth: CGFloat, safeRight: CGFloat) -> Bool {
        let right = containerWidth - max(0, safeRight)
        return x <= right && x >= right - zoneWidth(containerWidth: containerWidth)
    }

    /// Whether a touch that has been down for `heldFor` and moved `movement`
    /// may arm the gesture.
    static func shouldActivate(heldFor: TimeInterval, movement: CGFloat) -> Bool {
        heldFor >= holdDuration && movement <= allowableMovement
    }

    /// Brightness after dragging `deltaY` (positive = down) from `start`.
    /// A full-range change takes one `height` of travel; up is brighter.
    static func brightness(start: Double, deltaY: CGFloat, height: CGFloat) -> Double {
        guard height > 0, deltaY.isFinite, start.isFinite else { return min(1, max(0, start.isFinite ? start : 0)) }
        return min(1, max(0, start - Double(deltaY / height)))
    }
}

@MainActor @Observable
final class EdgeBrightnessModel {
    var level: Double = 0
    var isVisible = false
    private var hideTask: Task<Void, Never>?

    func begin(level: Double) {
        hideTask?.cancel()
        self.level = level
        withAnimation(.easeOut(duration: 0.15)) { isVisible = true }
    }

    func end() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(EdgeBrightnessGesture.fadeOutDelay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { self?.isVisible = false }
        }
    }
}

private struct EdgeBrightnessBar: View {
    let model: EdgeBrightnessModel
    private let barHeight: CGFloat = 180

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "sun.max.fill").font(.system(size: 16))
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(.white).frame(height: barHeight * model.level)
            }
            .frame(width: 6, height: barHeight)
            Text("\(Int((model.level * 100).rounded()))%")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.vertical, 12).padding(.horizontal, 10)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
        .padding(.trailing, 12)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Brightness")
        .accessibilityValue("\(Int((model.level * 100).rounded())) percent")
        .accessibilityIdentifier("edgeBrightnessBar")
    }
}

/// Zero-size UIKit anchor that attaches the long-press recognizer to the
/// hosting controller's view, so it sees touches without intercepting them.
private struct EdgeBrightnessRecognizerHost: UIViewRepresentable {
    let model: EdgeBrightnessModel
    let isEnabled: Bool

    func makeUIView(context: Context) -> AnchorView {
        let v = AnchorView()
        v.isUserInteractionEnabled = false
        v.coordinator = context.coordinator
        return v
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.recognizer?.isEnabled = isEnabled
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { coordinator?.detach(); return }
            coordinator?.attach(anchor: self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: EdgeBrightnessModel
        var isEnabled = true
        var recognizer: UILongPressGestureRecognizer?
        private weak var host: UIView?
        private var startLevel = 0.0
        private var startY: CGFloat = 0
        private let haptic = UIImpactFeedbackGenerator(style: .medium)

        init(model: EdgeBrightnessModel) { self.model = model }

        func attach(anchor: UIView) {
            var responder: UIResponder? = anchor
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let target = (responder as? UIViewController)?.view, target !== host else { return }
            detach()
            let lp = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            lp.minimumPressDuration = EdgeBrightnessGesture.holdDuration
            lp.allowableMovement = EdgeBrightnessGesture.allowableMovement
            lp.cancelsTouchesInView = false
            lp.delaysTouchesBegan = false
            lp.delegate = self
            lp.isEnabled = isEnabled
            target.addGestureRecognizer(lp)
            recognizer = lp
            host = target
        }

        func detach() {
            if let r = recognizer { r.view?.removeGestureRecognizer(r) }
            recognizer = nil
            host = nil
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, !UIAccessibility.isVoiceOverRunning, let host else { return false }
            let p = touch.location(in: host)
            return EdgeBrightnessGesture.zoneContains(
                x: p.x, containerWidth: host.bounds.width, safeRight: host.safeAreaInsets.right)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func handle(_ g: UILongPressGestureRecognizer) {
            guard let host else { return }
            switch g.state {
            case .began:
                startLevel = Double(UIScreen.main.brightness)
                startY = g.location(in: host).y
                haptic.impactOccurred()
                cancelOtherLongPresses(in: host, except: g)
                model.begin(level: startLevel)
            case .changed:
                let dy = g.location(in: host).y - startY
                let level = EdgeBrightnessGesture.brightness(
                    start: startLevel, deltaY: dy, height: host.bounds.height)
                UIScreen.main.brightness = CGFloat(level)
                model.level = level
            case .ended, .cancelled, .failed:
                model.end()
            default: break
            }
        }

        /// The edge hold wins inside the zone: cancel any in-flight text-selection
        /// long-press by toggling it off and on.
        private func cancelOtherLongPresses(in root: UIView, except mine: UIGestureRecognizer) {
            func walk(_ v: UIView) {
                for r in v.gestureRecognizers ?? [] where r !== mine && r is UILongPressGestureRecognizer && r.isEnabled {
                    r.isEnabled = false
                    r.isEnabled = true
                }
                v.subviews.forEach(walk)
            }
            walk(root)
        }
    }
}

private struct EdgeBrightnessModifier: ViewModifier {
    let isEnabled: Bool
    @AppStorage(EdgeBrightnessGesture.enabledKey) private var settingOn = true
    @State private var model = EdgeBrightnessModel()

    func body(content: Content) -> some View {
        content
            .background { EdgeBrightnessRecognizerHost(model: model, isEnabled: isEnabled && settingOn).allowsHitTesting(false) }
            .overlay(alignment: .trailing) {
                if model.isVisible { EdgeBrightnessBar(model: model).transition(.opacity) }
            }
    }
}

extension View {
    /// Task 0134: long-press then slide on the right edge to change brightness.
    func edgeBrightnessGesture(isEnabled: Bool = true) -> some View {
        modifier(EdgeBrightnessModifier(isEnabled: isEnabled))
    }
}
