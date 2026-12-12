// Purpose: Reports when a finger is down anywhere in the window, so the
// selection menu can hide during a selection-handle drag (task 0044). The
// handles belong to WebKit / PDFKit, so their drags are only visible from a
// recognizer on the window. It never claims or delays a touch.
//
// @coordinates-with: SelectionPopoverPresenter.swift, SelectionMenuState.swift

#if canImport(UIKit)
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct SelectionTouchObserver: UIViewRepresentable {
    /// Touches starting at a point (window space) this returns true for are not reported.
    let ignores: (CGPoint) -> Bool
    let onTouchBegan: () -> Void
    let onTouchEnded: () -> Void
    /// The window's safe area, in window space.
    let onSafeFrame: (CGRect) -> Void

    func makeUIView(context: Context) -> ObserverView { ObserverView() }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.recognizer.ignores = ignores
        view.recognizer.onTouchBegan = onTouchBegan
        view.recognizer.onTouchEnded = onTouchEnded
        view.onSafeFrame = onSafeFrame
    }

    static func dismantleUIView(_ view: ObserverView, coordinator: Void) {
        view.recognizer.view?.removeGestureRecognizer(view.recognizer)
    }

    final class ObserverView: UIView {
        let recognizer = TouchActivityRecognizer()
        var onSafeFrame: ((CGRect) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
            reportSafeFrame()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportSafeFrame()
        }

        private func reportSafeFrame() {
            guard let window else { return }
            let frame = window.bounds.inset(by: window.safeAreaInsets)
            // Deferred: layout can run inside a SwiftUI view update.
            Task { @MainActor [weak self] in self?.onSafeFrame?(frame) }
        }
    }
}

final class TouchActivityRecognizer: UIGestureRecognizer {
    var ignores: ((CGPoint) -> Bool)?
    var onTouchBegan: (() -> Void)?
    var onTouchEnded: (() -> Void)?
    private var tracked: Set<UITouch> = []

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let wasIdle = tracked.isEmpty
        for touch in touches where ignores?(touch.location(in: nil)) != true {
            tracked.insert(touch)
        }
        if wasIdle, !tracked.isEmpty { onTouchBegan?() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }

    override func reset() {
        super.reset()
        finish(tracked)
    }

    private func finish(_ touches: Set<UITouch>) {
        guard !tracked.isEmpty else { return }
        tracked.subtract(touches)
        if tracked.isEmpty { onTouchEnded?() }
    }
}
#endif
