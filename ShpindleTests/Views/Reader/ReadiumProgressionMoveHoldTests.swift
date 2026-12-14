// Task 0217: a move by progression (the restore's re-apply of a saved
// position, a progression jump) must hold the page it lands on through a
// relayout that comes before the next location is reported. The move unstuck
// the content anchor and only the next reported location stuck a new one, so
// a relayout in between (the line fit's inset, ~4 pt of height, in the
// ReaderRender gate's failures) reset the paged scroll to the chapter's first
// page, and that page was then held and saved: the book opened at page 1.
// Real WebKit navigator, so it runs in ReaderIntegration.

#if canImport(UIKit) && DEBUG
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumProgressionMoveHoldTests: XCTestCase {

    override func tearDown() async throws {
        EPUBReflowableSpreadView.willCompleteMove = nil
        try await super.tearDown()
    }

    /// The restore's move to the saved progression, then a relayout before the
    /// move has completed and a location was reported. At half the width the
    /// chapter has more pages and the scroll offset stays: a page nobody holds
    /// lands near 0.25, a held one keeps its text at 0.3 (a page is ~0.01).
    func testAProgressionMoveKeepsItsTextThroughARelayoutBeforeTheNextLocation() async throws {
        let (navigator, window, at) = try await openLongChapter(at: 0.3)
        defer { Self.close(navigator, window) }
        let spread = try XCTUnwrap(Self.spreadOnScreen(in: navigator.view), "no spread on screen")
        let opened = try await Self.progression(in: spread)
        XCTAssertEqual(opened, 0.3, accuracy: 0.02, "the open")

        var relaidOut = false
        EPUBReflowableSpreadView.willCompleteMove = { [weak navigator] spread in
            guard !relaidOut, let navigator else { return }
            relaidOut = true
            navigator.view.frame.size.width /= 2
            navigator.view.layoutIfNeeded()
            _ = try? await spread.webView.callAsyncJavaScript(
                "if (window.__vrAnchor) { await window.__vrAnchor.settle(); }",
                arguments: [:], in: nil, contentWorld: .page)
        }
        let went = await navigator.go(to: at(0.3), options: NavigatorGoOptions(animated: false))
        XCTAssertTrue(went, "the move to the saved progression was refused")
        XCTAssertTrue(relaidOut, "the relayout hook did not run")
        // The location the move reports, and Readium's own snap after a resize.
        try await Task.sleep(for: .milliseconds(500))

        let shown = try await Self.progression(in: spread)
        XCTAssertEqual(shown, 0.3, accuracy: 0.02, "the relayout moved the page to \(shown)")
        let reported = try XCTUnwrap(navigator.currentLocation?.locations.progression)
        XCTAssertEqual(reported, 0.3, accuracy: 0.02, "the reported (saved) place left the saved one")
    }

    // MARK: - Helpers

    private func openLongChapter(
        at progression: Double
    ) async throws -> (EPUBNavigatorViewController, UIWindow, (Double) -> ReadiumShared.Locator) {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let chapter = try XCTUnwrap(publication.readingOrder.first)
        let at: (Double) -> ReadiumShared.Locator = { progression in
            ReadiumShared.Locator(
                href: chapter.url(), mediaType: chapter.mediaType ?? .xhtml,
                locations: .init(progression: progression))
        }
        let navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: at(progression),
            config: .init(
                preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                    theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        let window = try Self.show(navigator)
        let shown = await navigator.waitUntilCurrentSpreadShown(timeout: .seconds(10))
        XCTAssertTrue(shown, "the spread was never shown")
        try await waitUntil("a location") { navigator.currentLocation != nil }
        return (navigator, window, at)
    }

    /// The reflowable spread under the middle of the navigator (Readium also
    /// keeps the neighbouring chapter's, off screen).
    private static func spreadOnScreen(in root: UIView) -> EPUBReflowableSpreadView? {
        let centre = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
        var pending = [root]
        while let view = pending.popLast() {
            if let spread = view as? EPUBReflowableSpreadView,
               spread.convert(spread.bounds, to: root).contains(centre) {
                return spread
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// Where in the chapter the page on screen starts, read in the page.
    private static func progression(in spread: EPUBReflowableSpreadView) async throws -> Double {
        let value = try await spread.webView.evaluateJavaScript(
            "Math.abs(window.scrollX) / document.scrollingElement.scrollWidth")
        return try XCTUnwrap((value as? NSNumber)?.doubleValue)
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
        window.isHidden = false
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
