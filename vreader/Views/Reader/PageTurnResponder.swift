// Purpose: Task 0057 — keeps a page turn from moving first responder in and out
// of the web view.
//
// Key decisions:
// - Readium turns user interaction off on its pagination view for the length of
//   every move. When a web view inside it is first responder, UIKit resigns it
//   and promotes it again, reloading the input views both times, synchronously
//   inside `goForward` / `goBackward`.
// - The navigator controller can be first responder itself (Readium makes it so
//   on appear, for hardware keys) and sits outside the pagination view.
// - Swipe turns only. WebKit takes first responder again on every single tap,
//   so for tap turns this just moves the same cost in front of the turn
//   (measured: finger-up to reveal got slower). A swipe never takes it back.
// - Only a first responder inside the navigator is taken: a text field
//   elsewhere keeps its keyboard.
//
// @coordinates-with: ReadiumEPUBHost+Navigation.swift

#if canImport(UIKit)
import UIKit

extension UIViewController {
    /// Becomes first responder when a view of this controller currently is.
    func takeFirstResponderFromSubviews() {
        guard viewIfLoaded?.containsFirstResponder == true else { return }
        becomeFirstResponder()
    }
}

private extension UIView {
    var containsFirstResponder: Bool {
        isFirstResponder || subviews.contains { $0.containsFirstResponder }
    }
}
#endif
