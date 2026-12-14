// Task 0181: since 0173 a location update awaits the spread's page script
// (its content anchor) before it is stored, and each update runs in a task of
// its own. An update read in the chapter the reader just left can then finish
// after the one read in the new chapter; it must not become the current
// location (it would be saved and synced as the reading position).
// Real WebKit navigator, so it runs in ReaderIntegration.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumLocationOrderTests: XCTestCase {

    func testALocationReadInTheChapterJustLeftDoesNotReplaceTheNewOne() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "multi-chapter-epub", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let chapter1 = try XCTUnwrap(publication.readingOrder.first)
        let chapter2 = try XCTUnwrap(publication.readingOrder.dropFirst().first)

        let navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: nil,
            config: .init(
                preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                    theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))

        // The first update read in chapter 1 is held before its anchor read
        // until the reader is in chapter 2 and that location is in.
        let gate = Gate()
        var held = false
        var results: [(href: String?, kept: Bool)] = []
        navigator.willReadContentAnchor = { locator in
            guard !held, locator.href.isEquivalentTo(chapter1.url()) else { return }
            held = true
            await gate.wait()
        }
        navigator.didComputeLocation = { location, kept in
            results.append((location?.href.string, kept))
        }

        let window = try Self.show(navigator)
        defer {
            gate.open()
            Self.close(navigator, window)
        }

        try await waitUntil("a chapter 1 location update is held") { held }

        let target = ReadiumShared.Locator(
            href: chapter2.url(), mediaType: chapter2.mediaType ?? .xhtml,
            locations: .init(progression: 0))
        let went = await navigator.go(to: target, options: NavigatorGoOptions(animated: false))
        XCTAssertTrue(went)
        try await waitUntil("the chapter 2 location is current") {
            navigator.currentLocation?.href.isEquivalentTo(chapter2.url()) == true
        }

        // The chapter 1 update finishes after the chapter 2 one. (Since task
        // 0212 chapter 2's first location comes once its spread is placed, and
        // its later updates, settle and show, may still be running: one of
        // them can finish first. The held one is still the late one.)
        let before = results.count
        gate.open()
        try await waitUntil("the held update finished") {
            results.dropFirst(before).contains { $0.href == chapter1.url().string }
        }

        let late = try XCTUnwrap(results.dropFirst(before).first { $0.href == chapter1.url().string })
        XCTAssertEqual(late.kept, false, "the late chapter 1 location replaced the newer one")
        XCTAssertTrue(
            navigator.currentLocation?.href.isEquivalentTo(chapter2.url()) == true,
            "current location went back to \(navigator.currentLocation?.href.string ?? "nil")")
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
        navigator.willReadContentAnchor = nil
        navigator.didComputeLocation = nil
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}

/// One-shot gate: waiters suspend until `open()`.
@MainActor
private final class Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let current = waiters
        waiters = []
        current.forEach { $0.resume() }
    }
}
#endif
