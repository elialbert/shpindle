// Task 0212 (review P1): a spread loaded at a progression alone moves there
// again after its layout settles (a relayout during the settle could leave it
// clamped at page 1). A newer move made while it settled must win: the replay
// must not take the reader back to the load's progression.
// Real WebKit navigator, so it runs in ReaderIntegration.

#if canImport(UIKit) && DEBUG
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumLoadMoveReplayTests: XCTestCase {

    override func tearDown() async throws {
        EPUBReflowableSpreadView.willReplayLoadProgression = nil
        EPUBReflowableSpreadView.willCompleteMove = nil
        try await super.tearDown()
    }

    /// The reader jumps to 0.8 while the load (at 0.3) settles after its move.
    func testAMoveDuringTheLoadSettleIsNotUndoneByTheReplay() async throws {
        try await assertAJumpDuringTheLoadWins { jump in
            EPUBReflowableSpreadView.willReplayLoadProgression = jump
        }
    }

    /// Review round 2: the reader jumps to 0.8 during the load's own move (it
    /// has scrolled to 0.3 and not completed yet). The load must not take
    /// that jump for its own move and replay 0.3 over it.
    func testAMoveDuringTheLoadsOwnMoveIsNotUndoneByTheReplay() async throws {
        try await assertAJumpDuringTheLoadWins { jump in
            EPUBReflowableSpreadView.willCompleteMove = jump
        }
    }

    private func assertAJumpDuringTheLoadWins(
        at install: (@escaping (EPUBReflowableSpreadView) async -> Void) -> Void
    ) async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let chapter = try XCTUnwrap(publication.readingOrder.first)
        func at(_ progression: Double) -> ReadiumShared.Locator {
            ReadiumShared.Locator(
                href: chapter.url(), mediaType: chapter.mediaType ?? .xhtml,
                locations: .init(progression: progression))
        }

        // Once only: the jump's own move passes the same hook. The hooks are
        // static and the neighbouring chapters load alongside (0226): chapter
        // 2 is smaller and often finishes first, and its own move (to its
        // start) passed the move hook first. The jump then went to a spread
        // without chapter 1 and was refused, so nothing moved the load under
        // test. Only the spread loading chapter 1 jumps.
        var jumped = false
        install { spread in
            guard !jumped, spread.spread.first.link.href == chapter.href else { return }
            jumped = true
            await spread.go(to: .locator(at(0.8)), animated: false)
        }

        let navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: at(0.3),
            config: .init(
                preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                    theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        let window = try Self.show(navigator)
        defer { Self.close(navigator, window) }

        try await waitUntil("the jump") { jumped }
        let shown = await navigator.waitUntilCurrentSpreadShown(timeout: .seconds(10))
        XCTAssertTrue(shown, "the spread was never shown")
        try await waitUntil("a location") { navigator.currentLocation != nil }
        // Let any late update in.
        try await Task.sleep(for: .milliseconds(500))

        let progression = try XCTUnwrap(navigator.currentLocation?.locations.progression)
        XCTAssertGreaterThan(progression, 0.6, "the load's replay undid the newer move: at \(progression)")
    }

    // MARK: - Helpers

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
