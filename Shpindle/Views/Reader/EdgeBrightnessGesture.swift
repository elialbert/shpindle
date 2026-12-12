import SwiftUI
import UIKit
import WebKit
import PDFKit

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

    /// Fraction of the view height that sweeps the whole 0...100% range.
    /// Eli QA (0151): a full-height stroke was too slow; 0.4 (within the 1/3 to 1/2
    /// brief) fits the full range in a comfortable thumb stroke on any device size.
    static let fullRangeTravelFraction: CGFloat = 0.4

    /// Brightness after dragging `deltaY` (positive = down) from `start`.
    /// A full-range change takes `fullRangeTravelFraction` of `height`; up is brighter.
    static func brightness(start: Double, deltaY: CGFloat, height: CGFloat) -> Double {
        guard height > 0, deltaY.isFinite, start.isFinite else { return min(1, max(0, start.isFinite ? start : 0)) }
        let travel = height * fullRangeTravelFraction
        return min(1, max(0, start - Double(deltaY / travel)))
    }

    /// Re-anchors the drag when the level is clamped, so reversing direction
    /// responds at once (no dead zone). Returns the new (startLevel, startY).
    static func rebased(level: Double, start: Double, startY: CGFloat, currentY: CGFloat)
        -> (start: Double, startY: CGFloat) {
        if level <= 0 || level >= 1 { return (level, currentY) }
        return (start, startY)
    }
}

/// Reads/writes the screen brightness. The simulator ignores writes to
/// `UIScreen.brightness`, so UI tests (DEBUG env EDGE_BRIGHTNESS_FAKE) use an
/// in-memory value that behaves like a real screen.
@MainActor
enum EdgeBrightnessScreen {
    #if DEBUG
    private static var fake: Double? = ProcessInfo.processInfo.environment["EDGE_BRIGHTNESS_FAKE"].flatMap(Double.init)
    #endif
    static var level: Double {
        get {
            #if DEBUG
            if let fake { return fake }
            #endif
            return Double(UIScreen.main.brightness)
        }
        set {
            // Task 0152: the low-light dimming follows the gesture live.
            defer { ScreenBrightness.shared.set(newValue) }
            #if DEBUG
            if fake != nil { fake = newValue; return }
            #endif
            UIScreen.main.brightness = CGFloat(newValue)
        }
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

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) { coordinator.teardown() }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { coordinator?.detach(); return }
            coordinator?.attach(anchor: self)
        }
    }

    /// Reports when the touch sequence is over (ended, failed or cancelled).
    final class EdgeLongPress: UILongPressGestureRecognizer {
        var onReset: (() -> Void)?
        override func reset() {
            super.reset()
            onReset?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: EdgeBrightnessModel
        var isEnabled = true
        var recognizer: EdgeLongPress?
        private weak var host: UIView?
        private var startLevel = 0.0
        private var startY: CGFloat = 0
        private var suppressedPans: [UIGestureRecognizer] = []
        private var suppressedLongPresses: [UIGestureRecognizer] = []
        private let haptic = UIImpactFeedbackGenerator(style: .medium)

        init(model: EdgeBrightnessModel) {
            self.model = model
            super.init()
        }

        func teardown() {
            detach()
        }

        /// Ends any in-flight gesture side effects. The brightness itself is left
        /// as the user set it (task 0151): it is never stored or put back.
        func endGesture() {
            endPanSuppression()
            endLongPressSuppression()
        }

        private func beginPanSuppression(in root: UIView) {
            func walk(_ v: UIView) {
                for r in v.gestureRecognizers ?? [] where r is UIPanGestureRecognizer && r.isEnabled {
                    r.isEnabled = false   // cancels the pan in flight
                    suppressedPans.append(r)
                }
                v.subviews.forEach(walk)
            }
            walk(root)
        }

        private func endPanSuppression() {
            suppressedPans.forEach { $0.isEnabled = true }
            suppressedPans.removeAll()
        }

        func attach(anchor: UIView) {
            var responder: UIResponder? = anchor
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let controller = responder as? UIViewController, let target = controller.viewIfLoaded,
                  target !== host else { return }
            hostController = controller
            detach()
            let lp = EdgeLongPress(target: self, action: #selector(handle(_:)))
            lp.onReset = { [weak self] in MainActor.assumeIsolated { self?.endLongPressSuppression() } }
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
            endGesture()
            if let r = recognizer { r.view?.removeGestureRecognizer(r) }
            recognizer = nil
            host = nil
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, !UIAccessibility.isVoiceOverRunning, let host,
                  hostController?.presentedViewController == nil else { return false }
            let p = touch.location(in: host)
            guard EdgeBrightnessGesture.zoneContains(
                x: p.x, containerWidth: host.bounds.width, safeRight: host.safeAreaInsets.right)
            else { return false }
            // Page content only: chrome, popovers and other controls keep their touches.
            guard let content = Self.pageContent(of: touch.view) else { return false }
            // Never over a text selection.
            guard !Self.hasSelection(in: content) else { return false }
            // The edge hold wins in the zone: from touch-down until it ends, the
            // page's own long-presses (text selection, links) sit out.
            suppressLongPresses(in: host, except: g)
            return true
        }

        private weak var hostController: UIViewController?

        private static func pageContent(of view: UIView?) -> UIView? {
            var v = view
            while let cur = v {
                if cur is WKWebView || cur is PDFView { return cur }
                v = cur.superview
            }
            return nil
        }

        private static func hasSelection(in view: UIView) -> Bool {
            if let pdf = view as? PDFView, pdf.currentSelection?.string?.isEmpty == false { return true }
            if let input = view as? UITextInput, let r = input.selectedTextRange, !r.isEmpty { return true }
            return view.subviews.contains { hasSelection(in: $0) }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func handle(_ g: UILongPressGestureRecognizer) {
            guard let host else { return }
            switch g.state {
            case .began:
                startLevel = EdgeBrightnessScreen.level
                beginPanSuppression(in: host)
                startY = g.location(in: host).y
                haptic.impactOccurred()
                model.begin(level: startLevel)
            case .changed:
                let dy = g.location(in: host).y - startY
                let level = EdgeBrightnessGesture.brightness(
                    start: startLevel, deltaY: dy, height: host.bounds.height)
                let rebased = EdgeBrightnessGesture.rebased(
                    level: level, start: startLevel, startY: startY, currentY: g.location(in: host).y)
                startLevel = rebased.start
                startY = rebased.startY
                EdgeBrightnessScreen.level = level
                model.level = EdgeBrightnessScreen.level
            case .ended, .cancelled, .failed:
                endPanSuppression()
                model.end()
            default: break
            }
        }

        private func suppressLongPresses(in root: UIView, except mine: UIGestureRecognizer) {
            endLongPressSuppression()
            func walk(_ v: UIView) {
                for r in v.gestureRecognizers ?? [] where r !== mine && r is UILongPressGestureRecognizer && r.isEnabled {
                    r.isEnabled = false
                    suppressedLongPresses.append(r)
                }
                v.subviews.forEach(walk)
            }
            walk(root)
        }

        private func endLongPressSuppression() {
            suppressedLongPresses.forEach { $0.isEnabled = true }
            suppressedLongPresses.removeAll()
        }
    }
}

private struct EdgeBrightnessModifier: ViewModifier {
    let isEnabled: Bool
    /// Task 0152: the bar dims with the page (Dark theme).
    let lowLight: Bool
    @AppStorage(EdgeBrightnessGesture.enabledKey) private var settingOn = true
    @State private var model = EdgeBrightnessModel()

    func body(content: Content) -> some View {
        content
            .background { EdgeBrightnessRecognizerHost(model: model, isEnabled: isEnabled && settingOn).allowsHitTesting(false) }
            .overlay(alignment: .trailing) {
                if model.isVisible {
                    EdgeBrightnessBar(model: model)
                        .lowLightDimmed(.multiply, isActive: lowLight)
                        .transition(.opacity)
                }
            }
    }
}

extension View {
    /// Task 0134: long-press then slide on the right edge to change brightness.
    func edgeBrightnessGesture(isEnabled: Bool = true, lowLight: Bool = false) -> some View {
        modifier(EdgeBrightnessModifier(isEnabled: isEnabled, lowLight: lowLight))
    }
}
