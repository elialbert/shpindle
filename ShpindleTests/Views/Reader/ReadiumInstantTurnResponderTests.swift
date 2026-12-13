// Task 0206: Readium switched user interaction off on its pagination view for
// every move. With the web view first responder (WebKit takes it on every
// single tap), UIKit then resigned it and promoted it again inside the turn,
// rebuilding the keyboard's input views both times on the main thread (the
// largest main-thread cost of a tap turn in the Time Profiler). A move without
// animation (every app page turn) now leaves interaction, and so the first
// responder, alone.
// Real WebKit navigator, so it runs in ReaderIntegration.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumInstantTurnResponderTests: XCTestCase {

    func testAnInstantTurnLeavesTheWebViewFirstResponderAndInteractive() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "multi-chapter-epub", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: nil,
            config: .init(
                preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                    theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        let window = try Self.show(navigator)
        defer { Self.close(navigator, window) }

        try await waitUntil("the first page is shown") {
            navigator.currentLocation != nil && Self.webView(in: navigator.view) != nil
        }
        let webView = try XCTUnwrap(Self.webView(in: navigator.view))
        let startHref = try XCTUnwrap(navigator.currentLocation?.href)
        // As a tap leaves it.
        XCTAssertTrue(webView.becomeFirstResponder())
        try await waitUntil("the web view is first responder") { Self.containsFirstResponder(webView) }

        let turn = Task { await navigator.goForward(options: NavigatorGoOptions(animated: false)) }
        // The move has started (it set its state before its first await).
        await Task.yield()
        XCTAssertTrue(Self.ancestorsAreInteractive(webView, upTo: navigator.view),
                      "an instant move switched user interaction off")
        XCTAssertTrue(Self.containsFirstResponder(webView), "an instant move resigned the web view")

        let turned = await turn.value
        XCTAssertTrue(turned)
        XCTAssertTrue(navigator.currentLocation?.href.isEquivalentTo(startHref) == true,
                      "expected a turn within the first chapter")
        XCTAssertTrue(Self.containsFirstResponder(webView))
        XCTAssertTrue(Self.ancestorsAreInteractive(webView, upTo: navigator.view))
    }

    // MARK: - Helpers

    private static func webView(in view: UIView) -> WKWebView? {
        if let webView = view as? WKWebView, webView.window != nil, !webView.isHidden { return webView }
        for subview in view.subviews { if let found = webView(in: subview) { return found } }
        return nil
    }

    private static func containsFirstResponder(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains { containsFirstResponder($0) }
    }

    private static func ancestorsAreInteractive(_ view: UIView, upTo root: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current {
            guard candidate.isUserInteractionEnabled else { return false }
            if candidate === root { return true }
            current = candidate.superview
        }
        return true
    }

    private func waitUntil(
        _ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out waiting until \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func show(_ navigator: EPUBNavigatorViewController) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.addChild(navigator)
        navigator.view.frame = window.bounds
        root.view.addSubview(navigator.view)
        navigator.didMove(toParent: root)
        return window
    }

    private static func close(_ navigator: EPUBNavigatorViewController, _ window: UIWindow) {
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
