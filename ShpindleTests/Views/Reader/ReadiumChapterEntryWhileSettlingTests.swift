// Task 0179 review: entering the next chapter while its spread is still
// settling (loaded, not yet shown) must not probe it for a frame: two
// animation frames can pass while the page is still hidden, and the snapshot
// would come off a blank page. Real WebKit, so it runs in ReaderIntegration.
// Task 0178: the turn now waits until that spread is shown before it slides,
// so the slide never starts on a settling spread and probes a visible page.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumChapterEntryWhileSettlingTests: XCTestCase {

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

        var caught = false
        for attempt in 1 ... 3 where !caught {
            let reader = try ChapterReader(publication: publication)
            defer { reader.close() }
            let decision = try await reader.enterNextChapterWhileItSettles(at: target)
            // The rule under review: a probe only for a page that is on screen.
            if decision.probed {
                XCTAssertTrue(decision.targetShown, "attempt \(attempt): probed a spread that was not shown")
                XCTAssertEqual(decision.targetAlpha, 1, accuracy: 0.001, "attempt \(attempt): probed a hidden spread")
            }
            XCTAssertTrue(reader.sampledViolations.isEmpty,
                          "attempt \(attempt): canSignalFrame while hidden: \(reader.sampledViolations)")
            if decision.enteredWhileSettling {
                XCTAssertTrue(decision.targetShown, "attempt \(attempt): slid to a spread that was not shown")
                XCTAssertEqual(decision.targetAlpha, 1, accuracy: 0.001, "attempt \(attempt): slid to a hidden spread")
                XCTAssertTrue(decision.probed, "attempt \(attempt): shown spread was not probed")
                caught = true
            }
        }
        XCTAssertTrue(caught, "never entered the chapter while its spread was settling")
    }
}

@MainActor
private final class ChapterReader: NSObject {
    struct Decision {
        var probed: Bool
        var targetLoaded: Bool
        var targetShown: Bool
        var targetAlpha: CGFloat
        /// The move started while the target spread was loaded but not shown.
        var enteredWhileSettling = false
    }

    private let window: UIWindow
    private let navigator: EPUBNavigatorViewController
    private var link: CADisplayLink?
    private var onTick: (() -> Void)?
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

    /// Waits (frame by frame) for the first chapter to be on screen and the
    /// second to be loaded but not yet shown, then moves to the second chapter
    /// without animation and returns what the slide decided when it ran.
    func enterNextChapterWhileItSettles(at target: ReadiumShared.Locator) async throws -> Decision {
        let decision: Decision = try await withCheckedThrowingContinuation { continuation in
            var moved = false
            var resumed = false
            var frames = 0
            onTick = { [weak self] in
                guard let self, !moved else { return }
                frames += 1
                guard let pagination = self.pagination else { return }
                let first = pagination.loadedViews[0] as? EPUBSpreadView
                let next = pagination.loadedViews[1] as? EPUBSpreadView
                let settling = next.map { $0.isSpreadLoaded && !$0.isSpreadShown } ?? false
                // Move at the first frame the next spread is settling; if the
                // window was missed, move anyway once it is shown (the attempt
                // then only checks the probe rule).
                guard first?.isSpreadShown == true, settling || next?.isSpreadShown == true || frames > 1200
                else { return }
                moved = true
                pagination.onSnapshotDecision = { view, probed in
                    let spread = view as? EPUBSpreadView
                    pagination.onSnapshotDecision = nil
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: Decision(
                        probed: probed,
                        targetLoaded: spread?.isSpreadLoaded ?? false,
                        targetShown: spread?.isSpreadShown ?? false,
                        targetAlpha: spread?.scrollView.alpha ?? 0,
                        enteredWhileSettling: settling))
                }
                Task { @MainActor in
                    let went = await self.navigator.go(to: target, options: NavigatorGoOptions(animated: false))
                    // A move that never reached the slide (refused, or a fade).
                    guard !resumed else { return }
                    resumed = true
                    pagination.onSnapshotDecision = nil
                    continuation.resume(throwing: CocoaError(.featureUnsupported, userInfo: [
                        NSDebugDescriptionErrorKey: "no non-animated slide (go returned \(went))",
                    ]))
                }
            }
        }
        // Let the slide finish so `release` is set.
        for _ in 0 ..< 100 where release == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        return decision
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
        onTick?()
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let match = find(type, in: sub) { return match } }
        return nil
    }

    func close() {
        link?.invalidate()
        link = nil
        onTick = nil
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
