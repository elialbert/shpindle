// Task 0053: turning pages must not rebuild a highlight. Readium re-creates
// every decoration when the page's web view changes size, so the line fit has
// to hold still across turns. Runs a real Readium navigator and coordinator.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumHighlightPageTurnTests: XCTestCase {

    func testTurningOntoAndPastAHighlightNeverRebuildsIt() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for height: CGFloat in [688, 736, 812, 874] {
            let reader = try await HighlightedReader(publication: publication, height: height)
            try await reader.highlightStartOfNextPage()
            let settledHeight = try await reader.number("window.innerHeight")
            try await reader.startCountingRemovals()

            // Onto the highlighted page, past it, back onto it, back off it.
            for forward in [true, true, false, false, true, false] {
                try await reader.turn(forward: forward)
                let now = try await reader.number("window.innerHeight")
                XCTAssertEqual(now, settledHeight, "window height \(height): the page resized on a turn")
            }
            let removals = try await reader.number("window.__removals")
            XCTAssertEqual(removals, 0, "window height \(height): the highlight was removed and re-added")
            let drawn = try await reader.number("document.querySelectorAll('[data-style=highlight]').length")
            XCTAssertEqual(drawn, 1, "window height \(height): the highlight should still be drawn")
            reader.close()
        }
    }
}

@MainActor
private final class HighlightedReader {
    private final class Box { var locators: [ReadiumShared.Locator] = [] }

    private let window: UIWindow
    private let navigator: EPUBNavigatorViewController
    private let coordinator: ReadiumReaderCoordinator
    private let adapter = ReadiumDecorationHighlightAdapter()
    private let box = Box()
    private let suiteName = "highlight-\(UUID().uuidString)"

    init(publication: Publication, height: CGFloat) async throws {
        let box = self.box
        coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0053", readerToken: UUID(),
            onLocationChange: { box.locators.append($0) },
            highlightAdapter: adapter)
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: nil,
            config: .init(
                preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                    theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        navigator.delegate = coordinator
        // Line fits are remembered here, not in the app's defaults.
        coordinator.lineFitDefaults = UserDefaults(suiteName: suiteName)!
        coordinator.attach(navigator: navigator, restoring: nil)
        adapter.attach(navigator: navigator, spineHrefs: publication.readingOrder.map(\.href))
        coordinator.installPageTurns(on: navigator)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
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

    /// Highlights the first paragraph that starts on the second page, from the
    /// first page, and waits for it to be drawn.
    func highlightStartOfNextPage() async throws {
        // Past the opening page, whose heading is not typical of the book.
        try await turn(forward: true)
        try await turn(forward: true)
        let quote = try await evaluate("""
            (function(){for(const p of document.querySelectorAll('p')){
            const t=p.firstChild;if(!t||t.nodeType!==3||t.length<40)continue;
            const r=document.createRange();r.setStart(t,0);r.setEnd(t,40);
            const x=r.getBoundingClientRect().left;
            if(x>=innerWidth&&x<2*innerWidth)return t.data.slice(0,40);}return ''})()
            """) as? String
        let text = try XCTUnwrap(quote.flatMap { $0.isEmpty ? nil : $0 }, "no paragraph on the next page")
        let href = try XCTUnwrap(box.locators.last).href.string
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "a", count: 64), fileByteCount: 1, format: .epub)
        adapter.apply(record: HighlightRecord(
            highlightId: UUID(),
            locator: Shpindle.Locator(
                bookFingerprint: fingerprint, href: href, progression: nil, totalProgression: nil,
                cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil,
                charRangeEndUTF16: nil, textQuote: text, textContextBefore: nil, textContextAfter: nil),
            anchor: nil, profileKey: "default", selectedText: text, color: "yellow", note: nil,
            createdAt: Date(), updatedAt: Date()))
        try await waitUntil("the highlight is drawn") {
            try await self.number("document.querySelectorAll('[data-style=highlight]').length") == 1
        }
    }

    /// Counts decoration elements taken out of the document from here on.
    func startCountingRemovals() async throws {
        _ = try await evaluate("""
            (function(){window.__removals=0;new MutationObserver(ms=>{for(const m of ms)
            for(const n of m.removedNodes)
            if(n.dataset&&(n.dataset.group||n.dataset.style))window.__removals++;})
            .observe(document.body,{subtree:true,childList:true});return 1})()
            """)
    }

    /// One animated turn, as a tap makes it, through to the page's reaction.
    func turn(forward: Bool) async throws {
        let reports = box.locators.count
        let offset = try await number("window.scrollX")
        if forward { coordinator.goToNextPage() } else { coordinator.goToPreviousPage() }
        await coordinator.pageTurns?.waitUntilIdle()
        try await waitUntil("the page moves") {
            try await self.number("window.scrollX") != offset
        }
        // The location report starts the line fit. Readium now and then moves
        // a test window's page without reporting it; start the fit ourselves
        // then, so every turn is followed by exactly one.
        for _ in 0..<40 where box.locators.count == reports {
            try await Task.sleep(for: .milliseconds(50))
        }
        if box.locators.count == reports { coordinator.refitLines() }
        try await settle()
    }

    /// Waits for the line fit the last location change started, for the web view
    /// to take the resulting size, and for the page to finish reacting to it.
    private func settle() async throws {
        await coordinator.lineFitTask?.value
        try await waitUntil("the web view takes the fitted size") {
            let fitted = self.navigator.view.bounds.height - self.navigator.additionalSafeAreaInsets.bottom
            return abs(CGFloat(try await self.number("window.innerHeight")) - fitted) <= 1
        }
        // Resize observers and Readium's re-layout both run on animation frames.
        // Only the page on screen is sure to get them.
        let onScreen = try XCTUnwrap(Self.webViews(in: navigator.view).first {
            abs($0.convert($0.bounds, to: window).minX) < 1
        })
        _ = try await onScreen.callAsyncJavaScript(
            "for(let i=0;i<4;i++){await new Promise(r=>requestAnimationFrame(r))}",
            contentWorld: .page)
    }

    func number(_ script: String) async throws -> Int {
        let value = try await evaluate(script)
        return try XCTUnwrap(value as? NSNumber, script).intValue
    }

    private func evaluate(_ script: String) async throws -> Any {
        try await navigator.evaluateJavaScript(script).get()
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
