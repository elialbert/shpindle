// Purpose: Task 0057 guard — a swipe turn must find no first responder inside
// the navigator's views (Readium disables them for every move, and UIKit then
// resigns and restores it on the main thread), and must not steal one from
// elsewhere.
//
// @coordinates-with PageTurnResponder.swift

import Testing
import UIKit
@testable import Shpindle

@Suite("PageTurnResponder", .serialized)
@MainActor
struct PageTurnResponderTests {

    /// Stands in for the navigator, which can be first responder itself.
    private final class Navigator: UIViewController {
        override var canBecomeFirstResponder: Bool { true }
    }

    /// A navigator with a nested field (the web view) and a field outside it.
    @MainActor private struct Screen {
        let window: UIWindow
        let navigator = Navigator()
        let inside = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        let outside = UITextField(frame: CGRect(x: 0, y: 100, width: 100, height: 40))

        init() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            window = UIWindow(windowScene: scene)
            let root = UIViewController()
            window.rootViewController = root
            window.makeKeyAndVisible()
            root.addChild(navigator)
            root.view.addSubview(navigator.view)
            navigator.didMove(toParent: root)
            let pages = UIView(frame: navigator.view.bounds)
            navigator.view.addSubview(pages)
            pages.addSubview(inside)
            root.view.addSubview(outside)
        }
    }

    @Test func takesFirstResponderFromANestedView() throws {
        let screen = try Screen()
        defer { screen.window.isHidden = true }
        #expect(screen.inside.becomeFirstResponder())

        screen.navigator.takeFirstResponderFromSubviews()

        #expect(screen.navigator.isFirstResponder)
        #expect(!screen.inside.isFirstResponder)
    }

    @Test func leavesAFirstResponderElsewhereAlone() throws {
        let screen = try Screen()
        defer { screen.window.isHidden = true }
        #expect(screen.outside.becomeFirstResponder())

        screen.navigator.takeFirstResponderFromSubviews()

        #expect(screen.outside.isFirstResponder)
        #expect(!screen.navigator.isFirstResponder)
    }
}
