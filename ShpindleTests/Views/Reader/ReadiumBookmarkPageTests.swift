// Task 0182: an EPUB bookmark keeps its page by its text. Saves a bookmark the
// way the reader's button does (the first words on the page), then checks with
// a real Readium navigator that the page script finds it on that page only,
// across turns, and after a font-size reflow a jump through the production
// locator mapping lands on the page holding it.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumBookmarkPageTests: XCTestCase {

    func testBookmarkTextFollowsItsPageThroughTurnsReflowAndJump() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = try await BookmarkReader(publication: publication)
        defer { reader.close() }
        for _ in 0..<3 { try await reader.turn(forward: true) }

        // Saved as the button saves it.
        let location = try XCTUnwrap(reader.navigator.currentLocation)
        let text = await reader.coordinator.findFirstVisibleText()
        XCTAssertEqual(text?.source, .page)
        // Task 0196: the real page pathname pairs with the real locator.
        XCTAssertEqual(
            ReadiumReaderCoordinator.textPairing(text, with: location), .fresh,
            "pathname \(text?.resource ?? "nil") vs href \(location.href.string)")
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "b", count: 64), fileByteCount: 1, format: .epub)
        let saved = ReadiumEPUBHost.bookmarkLocator(
            fingerprint: fingerprint, chapterHref: location.href.string, at: location, text: text)
        let quote = try XCTUnwrap(saved.textQuote, "the bookmark keeps the page's first words")
        let probe = { () async -> ReaderBookmarkVisibility.QuoteResult? in
            await reader.coordinator.bookmarkQuotesOnPage([
                .init(quote: quote, before: saved.textContextBefore, progression: saved.progression)
            ])?.first
        }

        let onPage = await probe()
        XCTAssertEqual(onPage, .onPage, "on the page it was saved on")
        try await reader.turn(forward: true)
        let nextPage = await probe()
        XCTAssertEqual(nextPage, .offPage, "not on the next page")
        try await reader.turn(forward: false)
        let back = await probe()
        XCTAssertEqual(back, .onPage, "back on it")

        // Reflow at a much bigger font, then go to the chapter start.
        try await reader.setFontSize(34)
        try await reader.go(to: ReadiumShared.Locator(
            href: location.href, mediaType: .xhtml, locations: .init(progression: 0)))
        let atStart = await probe()
        XCTAssertEqual(atStart, .offPage, "the chapter start is pages away")

        // The Bookmarks tab's jump, as the host makes it: the production
        // Shpindle → Readium mapping without the text, then the correction.
        let mapped = try XCTUnwrap(ReadiumEPUBReaderViewModel.readiumLocator(
            fromShpindle: saved, spineHrefs: publication.readingOrder.map(\.href)))
        let target = ReadiumShared.Locator(href: mapped.href, mediaType: mapped.mediaType, locations: mapped.locations)
        try await reader.jumpToBookmark(target, quote: .init(
            quote: quote, before: saved.textContextBefore, progression: saved.progression))
        let afterJump = await probe()
        XCTAssertEqual(afterJump, .onPage, "the jump lands on the page holding the bookmarked text")
    }

    /// Task 0196: VoiceOver turns pages inside Readium (`accessibilityScroll`),
    /// not through `PageTurnDriver`; the request hook must count it, so a
    /// bookmark-jump correction cannot override it.
    func testVoiceOverTurnCountsAsATurnRequest() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = try await BookmarkReader(publication: publication)
        defer { reader.close() }
        let driver = try XCTUnwrap(reader.coordinator.pageTurns)
        let before = driver.requestSerial
        XCTAssertTrue(reader.navigator.accessibilityScroll(.next))
        XCTAssertEqual(driver.requestSerial, before + 1, "bumped synchronously, before Readium navigates")
    }
}

@MainActor
private final class BookmarkReader {
    private final class Box { var locators: [ReadiumShared.Locator] = [] }

    private let window: UIWindow
    let navigator: EPUBNavigatorViewController
    let coordinator: ReadiumReaderCoordinator
    private let adapter = ReadiumDecorationHighlightAdapter()
    private let box = Box()
    private let suiteName = "bookmark-\(UUID().uuidString)"

    init(publication: Publication) async throws {
        let box = self.box
        coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0182", readerToken: UUID(),
            onLocationChange: { box.locators.append($0) },
            highlightAdapter: adapter)
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: nil,
            config: .init(
                preferences: Self.preferences(fontSize: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        navigator.delegate = coordinator
        coordinator.lineFitDefaults = UserDefaults(suiteName: suiteName)!
        coordinator.attach(navigator: navigator, restoring: nil)
        adapter.attach(navigator: navigator, spineHrefs: publication.readingOrder.map(\.href))
        coordinator.installPageTurns(on: navigator)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 812)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        root.addChild(navigator)
        navigator.view.frame = window.bounds
        root.view.addSubview(navigator.view)
        navigator.didMove(toParent: root)
        try await waitUntil("the book renders") { !self.box.locators.isEmpty }
        try await settle()
    }

    private static func preferences(fontSize: CGFloat) -> EPUBPreferences {
        ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(), calibratedFontSizePt: fontSize)
    }

    func turn(forward: Bool) async throws {
        let reports = box.locators.count
        let offset = try await number("window.scrollX")
        if forward { coordinator.goToNextPage() } else { coordinator.goToPreviousPage() }
        await coordinator.pageTurns?.waitUntilIdle()
        try await waitUntil("the page moves") { try await self.number("window.scrollX") != offset }
        try await waitUntil("the move is reported") { self.box.locators.count > reports }
        try await settle()
    }

    func setFontSize(_ size: CGFloat) async throws {
        let width = try await number("document.scrollingElement.scrollWidth")
        navigator.submitPreferences(Self.preferences(fontSize: size))
        try await waitUntil("the chapter re-paginates") {
            try await self.number("document.scrollingElement.scrollWidth") != width
        }
        try await settle()
    }

    func go(to locator: ReadiumShared.Locator) async throws {
        let reports = box.locators.count
        _ = await navigator.go(to: locator)
        try await waitUntil("the jump is reported") { self.box.locators.count > reports }
        try await settle()
    }

    func jumpToBookmark(
        _ target: ReadiumShared.Locator, quote: ReadiumReaderCoordinator.BookmarkQuote
    ) async throws {
        let landed = await coordinator.correctBookmarkJump(target, quote: quote)
        XCTAssertTrue(landed, "the jump ends on the text's page")
        try await settle()
    }

    private func settle() async throws {
        await coordinator.lineFitTask?.value
        let onScreen = try XCTUnwrap(Self.webViews(in: navigator.view).first {
            abs($0.convert($0.bounds, to: window).minX) < 1
        })
        _ = try await onScreen.callAsyncJavaScript(
            "for(let i=0;i<4;i++){await new Promise(r=>requestAnimationFrame(r))}",
            contentWorld: .page)
    }

    func number(_ script: String) async throws -> Int {
        let value = try await navigator.evaluateJavaScript(script).get()
        return try XCTUnwrap(value as? NSNumber, script).intValue
    }

    private func waitUntil(_ what: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<600 {
            if (try? await condition()) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting until \(what)")
        throw CancellationError()
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(webViews(in:))
    }

    func close() {
        coordinator.detach()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        adapter.detach()
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
