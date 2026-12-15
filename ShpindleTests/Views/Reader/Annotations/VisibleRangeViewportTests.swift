import Testing
import Foundation
import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@Suite("Visible range from the viewport (0223)")
struct VisibleRangeViewportTests {
    @Test func unchangedLocatorWithShrinkingViewportGivesTheNewRange() throws {
        let href = try #require(AnyURL(string: "ch2.xhtml"))
        func viewport(_ r: ClosedRange<Double>) -> NavigatorViewport {
            NavigatorViewport(resources: [.init(href: href, progression: r)], progression: 0.4...0.5)
        }
        // Same locator throughout; the viewport shrinks when the font is enlarged.
        #expect(ReadiumPositionBroadcast.visibleRange(in: viewport(0.0...1.0), href: "ch2.xhtml") == 0.0...1.0)
        #expect(ReadiumPositionBroadcast.visibleRange(in: viewport(0.0...0.4), href: "ch2.xhtml") == 0.0...0.4)
        // Unknown viewport or a chapter that is not on screen: unknown, so the split is conservative.
        #expect(ReadiumPositionBroadcast.visibleRange(in: nil, href: "ch2.xhtml") == nil)
        #expect(ReadiumPositionBroadcast.visibleRange(in: viewport(0.0...1.0), href: "ch3.xhtml") == nil)
    }
}
