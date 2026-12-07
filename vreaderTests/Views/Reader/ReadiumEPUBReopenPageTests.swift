// Task 0047: reopening an EPUB lands on the page it was left on. Runs a real
// Readium navigator and coordinator in a window of a chosen size.

#if canImport(UIKit)
import XCTest
import UIKit
import ReadiumNavigator
import ReadiumShared
@testable import vreader

@MainActor
final class ReadiumEPUBReopenPageTests: XCTestCase {

    /// Window heights whose line-fit remainder changes the column count.
    /// Before the fix each of these reopened one page earlier, every time.
    private let driftingHeights: [CGFloat] = [688, 736]

    func testReopeningRepeatedlyLandsOnTheSamePage() async throws {
        let publication = try await openFixture()
        for height in driftingHeights {
            let size = CGSize(width: 402, height: height)
            let first = try await Reader(publication: publication, size: size, initialLocation: nil)
            await first.turnForward(40)
            let left = try await first.settledPage()
            var saved = try XCTUnwrap(first.locators.last)
            first.close()

            for reopen in 1...3 {
                let reader = try await Reader(publication: publication, size: size, initialLocation: saved)
                let page = try await reader.settledPage()
                XCTAssertEqual(page.index, left.index, "height \(height), reopen \(reopen)")
                // Nothing the host would save may point anywhere else.
                XCTAssertEqual(
                    Set(reader.locators.compactMap(\.locations.progression)),
                    Set([saved.locations.progression].compactMap { $0 }),
                    "height \(height), reopen \(reopen)")
                saved = try XCTUnwrap(reader.locators.last)
                reader.close()
            }
        }
    }

    func testPageTurnAfterReopeningMovesOnFromTheSavedPage() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let first = try await Reader(publication: publication, size: size, initialLocation: nil)
        await first.turnForward(40)
        let left = try await first.settledPage()
        let saved = try XCTUnwrap(first.locators.last)
        first.close()

        let reader = try await Reader(publication: publication, size: size, initialLocation: saved)
        _ = try await reader.settledPage()
        await reader.turnForward(1)
        let page = try await reader.settledPage()
        XCTAssertEqual(page.index, left.index + 1)
        reader.close()
    }

    private func openFixture() async throws -> Publication {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return publication
    }
}

/// One open of the book, wired as `ReadiumNavigatorRepresentable` wires it.
@MainActor
private final class Reader {
    struct Page: Equatable { let index: Int; let count: Int; let height: Int }

    private final class Box { var locators: [ReadiumShared.Locator] = [] }

    private let window: UIWindow
    private let navigator: EPUBNavigatorViewController
    private let coordinator: ReadiumReaderCoordinator
    private let box = Box()

    /// Every location the host was told about (and would save).
    var locators: [ReadiumShared.Locator] { box.locators }

    init(publication: Publication, size: CGSize, initialLocation: ReadiumShared.Locator?) async throws {
        let box = self.box
        coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0047", readerToken: UUID(),
            onLocationChange: { box.locators.append($0) },
            highlightAdapter: ReadiumDecorationHighlightAdapter())
        let preferences = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20)
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: initialLocation,
            config: .init(
                preferences: preferences, editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        navigator.delegate = coordinator
        coordinator.attach(navigator: navigator, restoring: initialLocation)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        root.addChild(navigator)
        navigator.view.frame = CGRect(origin: .zero, size: size)
        root.view.addSubview(navigator.view)
        navigator.didMove(toParent: root)
        _ = try await settledPage()
    }

    func turnForward(_ count: Int) async {
        for _ in 0..<count {
            _ = await navigator.goForward(options: NavigatorGoOptions(animated: false))
        }
    }

    /// The column on screen, once it has held still for two seconds.
    func settledPage() async throws -> Page {
        var last: Page?
        var stable = 0
        for _ in 0..<120 {
            try await Task.sleep(nanoseconds: 250_000_000)
            let result = await navigator.evaluateJavaScript(
                "[Math.round(window.scrollX/window.innerWidth),"
                    + "Math.round(document.scrollingElement.scrollWidth/window.innerWidth),"
                    + "window.innerHeight]")
            guard case let .success(value) = result, let numbers = value as? [NSNumber],
                  numbers.count == 3, !box.locators.isEmpty else { continue }
            let page = Page(index: numbers[0].intValue, count: numbers[1].intValue, height: numbers[2].intValue)
            stable = page == last ? stable + 1 : 0
            last = page
            if stable >= 8 { return page }
        }
        return try XCTUnwrap(last, "the page never rendered")
    }

    func close() {
        coordinator.detach()
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
