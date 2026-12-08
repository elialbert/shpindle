// Task 0047: reopening an EPUB lands on the page it was left on. Runs a real
// Readium navigator and coordinator in a window of a chosen size.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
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

    /// Task 0050: the reopened book never shows another page on the way, and
    /// ink is only ever drawn on the page it belongs to.
    func testReopeningShowsOnlyTheSavedPageAndItsInk() async throws {
        let publication = try await openFixture()
        for height in driftingHeights {
            let size = CGSize(width: 402, height: height)
            let first = try await Reader(publication: publication, size: size, initialLocation: nil)
            await first.turnForward(40)
            let left = try await first.settledPage()
            let saved = try XCTUnwrap(first.locators.last)
            first.close()
            let ink = try await inkLayer(on: saved, publication: publication)

            let reader = try await Reader(
                publication: publication, size: size, initialLocation: saved, ink: ink)
            _ = try await reader.settledPage()
            let frames = reader.frames
            reader.close()

            let target = Frame.Page(index: left.index, count: left.count)
            XCTAssertEqual(
                frames.compactMap(\.shown).removingRepeats(), [target],
                "height \(height): pages put on screen")
            XCTAssertEqual(
                frames.filter(\.hasInk).compactMap(\.loaded).removingRepeats(), [target],
                "height \(height): pages ink was drawn on")
            XCTAssertEqual(
                frames.filter { $0.shown != nil }.map(\.hasInk).removingRepeats().last, true,
                "height \(height): the saved page ends with its ink")
            XCTAssertLessThanOrEqual(
                frames.map(\.hasInk).removingRepeats().filter { $0 }.count, 1,
                "height \(height): ink was drawn, cleared and drawn again")
        }
    }

    /// An ink layer holding one stroke anchored at `locator`.
    private func inkLayer(
        on locator: ReadiumShared.Locator, publication: Publication
    ) async throws -> InkPageLayerModel {
        let session = InkDrawingSession()
        _ = try await session.commitStroke(
            InkStroke(points: [InkPoint(x: 100, y: 100), InkPoint(x: 800, y: 100)]),
            pageAnchor: InkAnchorBuilder.makeAnchor(from: locator),
            layout: InkLayout(aspectRatio: 0.6, fontSize: 20, layoutId: InkConstants.readiumLayoutId),
            bookId: "task0050", bookFingerprintKey: "task0050", fileSha256: nil)
        let model = InkPageLayerModel()
        model.session = session
        model.readingOrderHrefs = publication.readingOrder.map { InkAnchorBuilder.normalizeHref($0.href) }
        model.contentBox = CGRect(x: 20, y: 20, width: 360, height: 600)
        return model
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

/// What one display frame held.
private struct Frame {
    struct Page: Equatable { let index: Int; let count: Int }
    /// The column the web view is on, whether or not it can be seen.
    let loaded: Page?
    /// The same, only when it can be seen.
    let shown: Page?
    let hasInk: Bool
}

/// Records the navigator once per display refresh, from native view state.
@MainActor
private final class FrameRecorder: NSObject {
    private(set) var frames: [Frame] = []
    private weak var root: UIView?
    private let ink: InkPageLayerModel?
    private var link: CADisplayLink?

    init(root: UIView, ink: InkPageLayerModel?) {
        self.root = root
        self.ink = ink
        super.init()
        link = CADisplayLink(target: self, selector: #selector(record))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func record() {
        guard let root else { return }
        let webView = Self.webViews(in: root).first {
            $0.convert($0.bounds, to: root).contains(CGPoint(x: root.bounds.midX, y: root.bounds.midY))
        }
        var loaded: Frame.Page?
        var visible = false
        if let webView, webView.scrollView.bounds.width > 0 {
            let scroll = webView.scrollView
            let width = scroll.bounds.width
            let count = Int((scroll.contentSize.width / width).rounded())
            if count > 1 {
                loaded = Frame.Page(index: Int((scroll.contentOffset.x / width).rounded()), count: count)
            }
            visible = sequence(first: webView as UIView, next: \.superview)
                .allSatisfy { !$0.isHidden && $0.alpha > 0.01 && $0.layer.mask == nil }
        }
        let hasInk = !(ink?.visibleInk().own.isEmpty ?? true)
        frames.append(Frame(loaded: loaded, shown: visible ? loaded : nil, hasInk: hasInk))
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        view.subviews.flatMap { ($0 as? WKWebView).map { [$0] } ?? webViews(in: $0) }
    }
}

private extension Array where Element: Equatable {
    func removingRepeats() -> [Element] {
        reduce(into: []) { if $0.last != $1 { $0.append($1) } }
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
    private var recorder: FrameRecorder?

    /// Every frame since the navigator was put on screen.
    var frames: [Frame] { recorder?.frames ?? [] }

    /// Every location the host was told about (and would save).
    var locators: [ReadiumShared.Locator] { box.locators }

    init(
        publication: Publication, size: CGSize, initialLocation: ReadiumShared.Locator?,
        ink: InkPageLayerModel? = nil
    ) async throws {
        let box = self.box
        coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0047", readerToken: UUID(),
            onLocationChange: {
                box.locators.append($0)
                ink?.updateLocator(
                    href: $0.href.string, progression: $0.locations.progression,
                    position: $0.locations.position)
            },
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
        if let ink { coordinator.installInkLayer(ink, on: navigator) }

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
        recorder = FrameRecorder(root: navigator.view, ink: ink)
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
        recorder?.stop()
        coordinator.detach()
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
