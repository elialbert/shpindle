// Task 0179 review: entering the next chapter while its spread is still
// settling (loaded, not yet shown) must not probe it for a frame: two
// animation frames can pass while the page is still hidden, and the snapshot
// would come off a blank page. Real WebKit, so it runs in ReaderIntegration.
// Task 0178: the turn now waits until that spread is shown before it slides,
// so the slide never starts on a settling spread and probes a visible page.
// Task 0221: the settling window used to be caught by sampling display frames,
// which missed it under load. The next chapter's own load move is now held
// (`EPUBReflowableSpreadView.willCompleteMove`, an existing DEBUG seam) so the
// spread stays loaded and hidden until the turn is waiting for it.

#if canImport(UIKit) && DEBUG
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumChapterEntryWhileSettlingTests: XCTestCase {

    override func tearDown() async throws {
        EPUBReflowableSpreadView.willCompleteMove = nil
        try await super.tearDown()
    }

    func testEnteringAChapterWhileItSettlesSlidesOnceItIsShown() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "multi-chapter-epub", withExtension: "epub", subdirectory: "DebugFixtures"))
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let chapter2 = try XCTUnwrap(publication.readingOrder.dropFirst().first)
        let target = ReadiumShared.Locator(
            href: chapter2.url(), mediaType: chapter2.mediaType ?? .xhtml,
            locations: .init(progression: 0))

        let hold = SettleHold(href: chapter2.url())
        EPUBReflowableSpreadView.willCompleteMove = { spread in await hold.pass(spread) }
        defer { hold.release() }

        let reader = try ChapterReader(publication: publication)
        defer { reader.close() }
        let decision = try await reader.enterNextChapterWhileItSettles(at: target, hold: hold)

        XCTAssertFalse(decision.slidWhileHeld, "slid to the chapter while its spread was still settling")
        XCTAssertTrue(decision.targetShown, "slid to a spread that was not shown")
        XCTAssertEqual(decision.targetAlpha, 1, accuracy: 0.001, "slid to a hidden spread")
        // The rule under review: a probe only for a page that is on screen;
        // and a shown page is probed.
        XCTAssertTrue(decision.probed, "shown spread was not probed")
        XCTAssertTrue(reader.sampledViolations.isEmpty,
                      "canSignalFrame while hidden: \(reader.sampledViolations)")
    }
}

/// Holds the next chapter's own load move (after `isSpreadLoaded`, before
/// `showSpread()`), so its spread settles for as long as the test needs.
/// Other spreads, and later moves of that spread, pass straight through.
@MainActor
private final class SettleHold {
    private let href: AnyURL
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    /// The held spread, once its load move reached the hook.
    private(set) weak var spread: EPUBReflowableSpreadView?
    /// Moves of the held spread that passed the hook while it was held (the turn's).
    private(set) var movesPassedWhileHeld = 0

    init(href: AnyURL) {
        self.href = href
    }

    var isHolding: Bool { continuation != nil }

    func pass(_ spread: EPUBReflowableSpreadView) async {
        guard spread.spread.first.link.url().isEquivalentTo(href) else { return }
        if self.spread == nil, !released, !spread.isSpreadShown {
            self.spread = spread
            await withCheckedContinuation { continuation = $0 }
        } else if spread === self.spread, isHolding {
            movesPassedWhileHeld += 1
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class ChapterReader: NSObject {
    struct Decision {
        var probed: Bool
        var targetShown: Bool
        var targetAlpha: CGFloat
        /// The slide decided while the target's load move was still held.
        var slidWhileHeld: Bool
    }

    private let window: UIWindow
    private let navigator: EPUBNavigatorViewController
    private var link: CADisplayLink?
    /// Spreads seen reporting `canSignalFrame` while not fully visible.
    private(set) var sampledViolations: [String] = []

    init(publication: Publication) throws {
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: nil,
            config: .init(
                preferences: ReadiumEPUBReaderViewModel.epubPreferences(
                    theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20),
                editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        super.init()
        root.addChild(navigator)
        navigator.view.frame = window.bounds
        root.view.addSubview(navigator.view)
        navigator.didMove(toParent: root)
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    var pagination: PaginationView? { Self.find(PaginationView.self, in: navigator.view) }
    var release: PaginationView.SnapshotRelease? { pagination?.lastSnapshotRelease }

    /// Waits for the first chapter to be on screen and the second to be
    /// loaded and held before it shows, moves to the second chapter without
    /// animation, releases the hold once the turn waits for that spread (or
    /// has already slid), and returns what the slide decided.
    func enterNextChapterWhileItSettles(
        at target: ReadiumShared.Locator, hold: SettleHold
    ) async throws -> Decision {
        // Event-driven waits: the bounds only stop a broken run from hanging.
        let shown = await navigator.waitUntilCurrentSpreadShown(timeout: .seconds(30))
        XCTAssertTrue(shown, "first chapter never shown")
        try await Self.waitUntil("next chapter's load move held") { hold.isHolding }
        let pagination = try XCTUnwrap(pagination)
        let next = try XCTUnwrap(hold.spread)
        XCTAssertTrue(next.isSpreadLoaded && !next.isSpreadShown, "held spread is not settling")
        XCTAssertTrue(pagination.loadedViews[1] === next, "held spread is not the next one")

        var decision: Decision?
        pagination.onSnapshotDecision = { view, probed in
            pagination.onSnapshotDecision = nil
            let spread = view as? EPUBSpreadView
            decision = Decision(
                probed: probed,
                targetShown: spread?.isSpreadShown ?? false,
                targetAlpha: spread?.scrollView.alpha ?? 0,
                slidWhileHeld: hold.isHolding)
        }
        defer { pagination.onSnapshotDecision = nil }
        // The turn waits on the hold: never let it give up meanwhile.
        pagination.onDemandLoadTimeout = 60
        var went: Bool?
        Task { @MainActor in
            went = await self.navigator.go(to: target, options: NavigatorGoOptions(animated: false))
        }
        // The turn has moved the held spread and waits for it to show, beside
        // the preload loop. A turn that does not wait slides first instead.
        try await Self.waitUntil("turn waiting for the settling spread, or slid") {
            decision != nil || went != nil
                || (hold.movesPassedWhileHeld > 0 && next.pendingWaiterCount >= 2)
        }
        hold.release()
        try await Self.waitUntil("slide decided") { decision != nil || went != nil }
        let result = try XCTUnwrap(decision, "no non-animated slide (go returned \(String(describing: went)))")
        // Let the slide finish so `release` is set.
        try await Self.waitUntil("snapshot released") { self.release != nil }
        return result
    }

    private static func waitUntil(
        _ what: String, timeout: Duration = .seconds(30), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw CocoaError(.userCancelled, userInfo: [NSDebugDescriptionErrorKey: "timed out: \(what)"])
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @objc private func tick() {
        if let pagination {
            for (index, view) in pagination.loadedViews {
                guard let spread = view as? EPUBSpreadView, spread.canSignalFrame else { continue }
                if !spread.isSpreadLoaded || spread.scrollView.alpha < 1 {
                    sampledViolations.append("index \(index) alpha \(spread.scrollView.alpha)")
                }
            }
        }
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let match = find(type, in: sub) { return match } }
        return nil
    }

    func close() {
        link?.invalidate()
        link = nil
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
