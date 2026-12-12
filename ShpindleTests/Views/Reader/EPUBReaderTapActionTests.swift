import CoreGraphics
import Testing
@testable import Shpindle

@Suite("EPUB image tap routing")
struct EPUBReaderTapActionTests {
    private let viewport = CGRect(x: 0, y: 0, width: 300, height: 600)
    private let illustration = CGRect(x: 0, y: 200, width: 300, height: 200)

    @Test(arguments: [false, true])
    func imageSideTapsTurnPages(chromeVisible: Bool) {
        for frame in [illustration, viewport] {
            #expect(action(x: 50, image: frame, chrome: chromeVisible) == .reader(.previousPage))
            #expect(action(x: 250, image: frame, chrome: chromeVisible) == .reader(.nextPage))
        }
    }

    @Test(arguments: [false, true])
    func centeredIllustrationOpensViewer(chromeVisible: Bool) {
        #expect(action(x: 150, image: illustration, chrome: chromeVisible) == .openImage)
    }

    @Test
    func centerTapsOnImageDominatedPagesPreserveHUDAndOpenViewerWhenVisible() {
        #expect(action(x: 150, image: viewport) == .reader(.toggleChrome))
        #expect(action(x: 150, image: viewport, chrome: true) == .openImage)
        let atThreshold = CGRect(x: 0, y: 0, width: 300, height: 480)
        #expect(action(x: 150, image: atThreshold) == .reader(.toggleChrome))
        #expect(action(x: 150, image: atThreshold, chrome: true) == .openImage)
        let justBelowThreshold = CGRect(x: 0, y: 0, width: 300, height: 479)
        #expect(action(x: 150, image: justBelowThreshold) == .openImage)
    }

    @Test
    func coverageUsesVisibleArea() {
        let partlyOffscreen = CGRect(x: 0, y: -250, width: 300, height: 650)
        #expect(action(x: 150, image: partlyOffscreen) == .openImage)
    }

    @Test
    func ornamentAndImageOutsideTapDoNotOpenViewer() {
        let ornament = CGRect(x: 135, y: 285, width: 30, height: 30)
        let outsideTap = CGRect(x: 10, y: 200, width: 80, height: 200)
        #expect(action(x: 150, image: ornament) == .reader(.toggleChrome))
        #expect(action(x: 150, image: outsideTap) == .reader(.toggleChrome))
    }

    @Test
    func ordinaryTapsPreserveHUDDismissalAndPageTurns() {
        #expect(action(x: 50, image: nil, chrome: true) == .reader(.toggleChrome))
        #expect(action(x: 250, image: nil, chrome: true) == .reader(.toggleChrome))
        #expect(action(x: 50, image: nil) == .reader(.previousPage))
        #expect(action(x: 150, image: nil) == .reader(.toggleChrome))
        #expect(action(x: 250, image: nil) == .reader(.nextPage))
    }

    private func action(x: CGFloat, image: CGRect?, chrome: Bool = false) -> EPUBReaderTapAction {
        EPUBReaderTapAction.resolve(
            at: CGPoint(x: x, y: 300), viewport: viewport, imageFrame: image, isChromeVisible: chrome
        )
    }
}
