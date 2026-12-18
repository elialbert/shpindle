import PDFKit
import Testing
import UIKit
@testable import Shpindle

@MainActor
@Suite("PDF teammate annotations (task 0099)")
struct PDFTeammateAnnotationRendererTests {
    static let sara = TeamMember(id: "b", initial: "S", colorSlot: 4)

    func fixture() throws -> (PDFView, PDFTeammateAnnotationRenderer) {
        let url = try #require(Bundle(for: PDFTeammateBundleToken.self).url(
            forResource: "multi-page-pdf", withExtension: "pdf", subdirectory: "DebugFixtures")
            ?? Bundle.main.url(forResource: "multi-page-pdf", withExtension: "pdf", subdirectory: "DebugFixtures"))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        view.document = PDFDocument(url: url)
        let renderer = PDFTeammateAnnotationRenderer()
        renderer.pdfView = view
        return (view, renderer)
    }

    static func item(page: Int, quote: String) -> TeammateAnnotationDisplay {
        .init(annotation: .init(
            id: "p1", userId: "b", kind: .highlight, quote: quote, note: nil, href: nil,
            progression: nil, totalProgression: nil, page: page, textBefore: nil, textAfter: nil),
              member: sara)
    }

    @Test("replyFrames keeps every reply badge on the page, stacking upward near the bottom")
    func replyFrames_stayInsidePage() {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let near = CGRect(x: 10, y: 20, width: 14, height: 12)
        let bottom = PDFTeammateAnnotationRenderer.replyFrames(base: near, slot: 1, count: 3, pageBounds: page)
        #expect(bottom.count == 3)
        #expect(bottom.allSatisfy { page.contains($0) })
        #expect(Set(bottom.map(\.minY)).count == 3, "badges do not overlap each other")
        #expect(bottom.allSatisfy { !$0.intersects(near) }, "nor the root badge")
        let mid = CGRect(x: 10, y: 400, width: 14, height: 12)
        let roomy = PDFTeammateAnnotationRenderer.replyFrames(base: mid, slot: 1, count: 3, pageBounds: page)
        #expect(roomy.map(\.minY) == [386, 372, 358], "with room they stack down the margin as before")
    }

    @Test func drawsOnItsPageAndClearsWhenEmptied() throws {
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        let before = page.annotations.count
        renderer.setDisplays([Self.item(page: 0, quote: "quick brown fox")])
        #expect(renderer.annotationMap["p1"]?.isEmpty == false)
        #expect(page.annotations.count > before)
        renderer.setDisplays([])
        #expect(renderer.annotationMap.isEmpty)
        #expect(page.annotations.count == before)
    }

    @Test func hitTestFindsItAndIsNotTheUsersHighlightMap() throws {
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        renderer.setDisplays([Self.item(page: 0, quote: "quick brown fox")])
        let rect = try #require(renderer.annotationMap["p1"]?.first(where: { $0.type != "FreeText" })?.bounds)
        let hit = renderer.annotationId(atPagePoint: CGPoint(x: rect.midX, y: rect.midY), onPage: page)
        #expect(hit?.id == "p1")
        #expect(renderer.annotationId(atPagePoint: CGPoint(x: -500, y: -500), onPage: page) == nil)
    }

    @Test func aLoneBadgeTapResolvesToItsAnnotation() throws {
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        renderer.setDisplays([Self.item(page: 0, quote: "quick brown fox")])
        let badge = try #require(renderer.annotationMap["p1"]?.first(where: { $0.type == "FreeText" })?.bounds)
        let hit = renderer.annotationId(atPagePoint: CGPoint(x: badge.midX, y: badge.midY), onPage: page)
        #expect(hit?.id == "p1")
    }

    /// Task 0166: the overlap list is about text; a badge is resolved on its own
    /// (`badgeHit`, exact bounds) before it.
    @Test func multiHitListsTeammateTextAndBadgeHitIsSeparate() throws {
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        renderer.setDisplays([Self.item(page: 0, quote: "quick brown fox")])
        let rect = try #require(renderer.annotationMap["p1"]?.first(where: { $0.type != "FreeText" })?.bounds)
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        #expect(renderer.annotationIds(atPagePoint: mid, onPage: page) == ["p1"])
        #expect(renderer.badgeHit(atPagePoint: mid, onPage: page) == nil)
        let badge = try #require(renderer.badgeMap["p1"]?.bounds)
        let top = CGPoint(x: badge.midX, y: badge.maxY - 1)
        #expect(renderer.annotationIds(atPagePoint: top, onPage: page).isEmpty)
        #expect(renderer.badgeHit(atPagePoint: top, onPage: page)?.id == "p1")
        #expect(renderer.annotationIds(atPagePoint: CGPoint(x: -500, y: -500), onPage: page).isEmpty)
        renderer.setDisplays([])
        #expect(renderer.badgeMap.isEmpty)
    }

    /// Task 0229: the badge sits in the left margin, never over the page's text.
    @Test func badgeSitsLeftOfAllPageTextAndInsidePage() throws {
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        renderer.setDisplays([Self.item(page: 0, quote: "quick brown fox")])
        let badge = try #require(renderer.badgeMap["p1"]?.bounds)
        let bounds = page.bounds(for: .cropBox)
        #expect(bounds.contains(badge))
        var checked = 0
        for index in 0..<page.numberOfCharacters {
            let rect = page.characterBounds(at: index)
            guard rect.size.width > 0, rect.size.height > 0 else { continue }
            checked += 1
            #expect(!rect.intersects(badge), "badge \(badge) covers character \(index) at \(rect), page \(bounds)")
        }
        #expect(checked > 100)
    }

    /// Task 0229: with `SHOTS_DIR` set (TEST_RUNNER_SHOTS_DIR), writes the page with
    /// two teammates' badges stacked in the margin, for the screenshot.
    @Test func writesMarginBadgeScreenshotWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        let other = TeammateAnnotationDisplay(
            annotation: .init(id: "p2", userId: "c", kind: .highlight, quote: "quick brown fox", note: nil, href: nil,
                              progression: nil, totalProgression: nil, page: 0, textBefore: nil, textAfter: nil),
            member: TeamMember(id: "c", initial: "T", colorSlot: 1))
        renderer.setDisplays([Self.item(page: 0, quote: "Lorem ipsum dolor"), other])
        let image = page.thumbnail(of: CGSize(width: 612, height: 792), for: .cropBox)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try #require(image.pngData()).write(to: URL(fileURLWithPath: dir + "/0229-pdf-badges.png"))
    }

    /// Task 0230: the initial's ink is centred in the badge, not sitting at the top or bottom.
    @Test func badgeInitial_isCentredVertically() throws {
        let side = 40
        let badge = PDFTeammateBadgeAnnotation(
            bounds: CGRect(x: 0, y: 0, width: side, height: side), forType: .freeText, withProperties: nil)
        badge.contents = "E"
        badge.font = .systemFont(ofSize: 24, weight: .semibold)
        badge.fontColor = .white
        badge.color = .black
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        badge.draw(with: .cropBox, in: ctx)
        let data = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        var rows: [Int] = []
        for y in 0..<side where (0..<side).contains(where: { data[(y * side + $0) * 4] > 128 }) { rows.append(y) }
        let first = try #require(rows.first), last = try #require(rows.last)
        #expect(abs((first + last + 1) - side) <= 2, "ink spans rows \(first)...\(last) of \(side)")
    }

    @Test func badgeFrame_isLevelWithTheLineAndClampedInsideThePage() {
        let page = CGRect(x: 0, y: 0, width: 400, height: 600)
        let mid = PDFTeammateAnnotationRenderer.badgeFrame(
            besideLine: CGRect(x: 200, y: 300, width: 100, height: 12), textLeft: 60, pageBounds: page)
        #expect(mid.maxX <= 60 && mid.minX >= 0)
        #expect(mid.midY == 306)
        // A first line at the very top of the page is not pushed over the edge.
        let top = PDFTeammateAnnotationRenderer.badgeFrame(
            besideLine: CGRect(x: 60, y: 596, width: 100, height: 4), textLeft: 60, pageBounds: page)
        #expect(top.maxY <= 600 && top.minX >= 0)
        // A margin too narrow for the badge stays on the page.
        let narrow = PDFTeammateAnnotationRenderer.badgeFrame(
            besideLine: CGRect(x: 5, y: 300, width: 100, height: 12), textLeft: 5, pageBounds: page)
        #expect(narrow.minX == 0)
    }

    @Test func usersOwnAnnotationsStayOnTopOfTeammates() throws {
        let (view, renderer) = try fixture()
        let page = try #require(view.document?.page(at: 0))
        let own = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 10), forType: .highlight, withProperties: nil)
        page.addAnnotation(own)
        renderer.ownAnnotations = { [own] }
        renderer.setDisplays([Self.item(page: 0, quote: "quick brown fox")])
        #expect(renderer.annotationMap["p1"]?.isEmpty == false)
        #expect(page.annotations.last === own)
        renderer.setDisplays([])
        #expect(page.annotations.contains { $0 === own })
    }

    @Test func missingQuoteOrWrongPageDrawsNothing() throws {
        let (view, renderer) = try fixture()
        renderer.setDisplays([Self.item(page: 0, quote: "text that is nowhere"), Self.item(page: 99, quote: "quick brown fox")])
        #expect(renderer.annotationMap.isEmpty)
        _ = view
    }
}

@MainActor
@Suite("PDF teammate quote anchoring (task 0148)")
struct PDFTeammateQuoteAnchoringTests {
    /// A one-page PDF with each string drawn on its own line.
    static func pdf(lines: [String]) -> PDFDocument { pdf(pages: [lines]) }

    static func pdf(pages: [[String]]) -> PDFDocument {
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16)]
            for lines in pages {
                context.beginPage()
                for (index, line) in lines.enumerated() {
                    (line as NSString).draw(at: CGPoint(x: 40, y: 60 + CGFloat(index) * 30), withAttributes: attrs)
                }
            }
        }
        return PDFDocument(data: data) ?? PDFDocument()
    }

    func renderer(lines: [String]) -> (PDFView, PDFTeammateAnnotationRenderer) {
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        view.document = Self.pdf(lines: lines)
        let renderer = PDFTeammateAnnotationRenderer()
        renderer.pdfView = view
        return (view, renderer)
    }

    private func highlightCount(_ renderer: PDFTeammateAnnotationRenderer) -> Int {
        renderer.annotationMap["p1"]?.filter { $0.type != "FreeText" }.count ?? 0
    }

    @Test func quoteAcrossALineBreakAnchorsOnBothLines() {
        let (view, r) = renderer(lines: ["The quick brown fox", "jumps over the lazy dog"])
        r.setDisplays([PDFTeammateAnnotationRendererTests.item(page: 0, quote: "brown fox jumps over")])
        #expect(highlightCount(r) == 2)
        _ = view
    }

    @Test func curlyQuotesMatchStraightOnes() {
        let (view, r) = renderer(lines: ["She said \"don't stop\" and left."])
        r.setDisplays([PDFTeammateAnnotationRendererTests.item(page: 0, quote: "\u{201C}don\u{2019}t stop\u{201D}")])
        #expect(highlightCount(r) >= 1)
        _ = view
    }

    @Test func doubledSpacesAndNBSPCollapse() {
        let (view, r) = renderer(lines: ["Alpha beta gamma delta"])
        r.setDisplays([PDFTeammateAnnotationRendererTests.item(page: 0, quote: "beta  gamma\u{00A0}delta")])
        #expect(highlightCount(r) >= 1)
        _ = view
    }

    @Test func missingQuoteStillDrawsNothing() {
        let (view, r) = renderer(lines: ["Alpha beta gamma delta"])
        r.setDisplays([PDFTeammateAnnotationRendererTests.item(page: 0, quote: "nowhere to be found")])
        #expect(r.annotationMap.isEmpty)
        _ = view
    }

    @Test func quoteOnlyOnAnotherPageDrawsNothingOnThisPage() {
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        view.document = Self.pdf(pages: [["First page text"], ["Second page walrus"]])
        let r = PDFTeammateAnnotationRenderer()
        r.pdfView = view
        r.setDisplays([PDFTeammateAnnotationRendererTests.item(page: 0, quote: "walrus")])
        #expect(r.annotationMap.isEmpty)
        // Drawn on page 0 would put annotations there; a document-wide search that
        // picks the page-1 hit must not leave one on page 0 or 1.
        #expect(view.document?.page(at: 0)?.annotations.isEmpty == true)
        #expect(view.document?.page(at: 1)?.annotations.isEmpty == true)
        r.setDisplays([PDFTeammateAnnotationRendererTests.item(page: 1, quote: "walrus")])
        #expect(highlightCount(r) >= 1)
    }

    private func matched(_ quote: String, in text: String) -> String? {
        PDFTeammateAnnotationRenderer.matchRange(of: quote, in: text).map { (text as NSString).substring(with: $0) }
    }

    @Test func canonicalAndDiacriticEquivalence() {
        #expect(matched("caf\u{E9}", in: "a cafe\u{301} au lait") == "cafe\u{301}")
        #expect(matched("cafe\u{301}", in: "a caf\u{E9} au lait") == "caf\u{E9}")
        #expect(matched("cafe", in: "a caf\u{E9} au lait") == "caf\u{E9}")
    }

    @Test func lengthChangingFoldsMapBackExactly() {
        #expect(matched("STRASSE", in: "Die Stra\u{DF}e is long") == "Stra\u{DF}e")
        #expect(matched("strasse", in: "Die Stra\u{DF}e is long") == "Stra\u{DF}e")
        #expect(matched("Stra\u{DF}e", in: "die STRASSE here") == "STRASSE")
        #expect(matched("o\u{FB03}ce", in: "an office here") == "office")
        #expect(matched("office", in: "an o\u{FB03}ce here") == "o\u{FB03}ce")
    }

    @Test func matchMustNotStartOrEndInsideAFoldedScalar() {
        #expect(matched("s", in: "Stra\u{DF}e") == "S")
        #expect(matched("ss", in: "ss Stra\u{DF}e") == "ss")
        #expect(matched("sse", in: "Stra\u{DF}e") == "\u{DF}e")
        #expect(matched("tras", in: "Stra\u{DF}e") == nil)
    }

    @Test func picksTheFirstAlignedOccurrence() {
        let text = "no fish, o\u{FB03}ce, office"
        let range = PDFTeammateAnnotationRenderer.matchRange(of: "office", in: text)
        #expect(range?.location == 9)
        #expect(matched("office", in: text) == "o\u{FB03}ce")
    }

    @Test func fallbackSearchStaysOnTheTargetPage() throws {
        let doc = Self.pdf(pages: [["walrus on one"], ["walrus on two"], ["nothing"]])
        for index in 0...1 {
            let page = try #require(doc.page(at: index))
            let found = try #require(PDFTeammateAnnotationRenderer.findStringSelection(for: "walrus", on: page))
            #expect(found.pages.count == 1 && found.pages.first === page)
            #expect((found.string ?? "").lowercased().contains("walrus"))
        }
        #expect(try PDFTeammateAnnotationRenderer.findStringSelection(for: "walrus", on: #require(doc.page(at: 2))) == nil)
    }

    @Test func reorderedCombiningMarksAreCanonicallyEquivalent() {
        let quote = "\u{5E9}\u{5B8}\u{5C1}"
        let text = "\u{5E9}\u{5C1}\u{5B8} word \u{5E9}\u{5B8}\u{5C1}"
        let range = PDFTeammateAnnotationRenderer.matchRange(of: quote, in: text)
        #expect(range == NSRange(location: 0, length: 3))
    }

    @Test func matchRangeMapsBackToUTF16Offsets() {
        let text = "caf\u{E9} \u{1F600}  The   Quick\r\nBrown fox"
        let range = PDFTeammateAnnotationRenderer.matchRange(of: "quick brown", in: text)
        #expect(range.map { (text as NSString).substring(with: $0) } == "Quick\r\nBrown")
    }

    @Test func longQuoteMatchesOnAPrefix() {
        let body = String(repeating: "word ", count: 80)
        let text = body + "tail"
        let range = PDFTeammateAnnotationRenderer.matchRange(of: body + "different ending", in: text)
        #expect(range?.location == 0)
    }

    @Test func absentOrEmptyQuoteIsNil() {
        #expect(PDFTeammateAnnotationRenderer.matchRange(of: "zzz", in: "abc") == nil)
        #expect(PDFTeammateAnnotationRenderer.matchRange(of: "  ", in: "abc") == nil)
    }
}

private final class PDFTeammateBundleToken {}
