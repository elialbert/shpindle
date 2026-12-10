import PDFKit
import Testing
import UIKit
@testable import vreader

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

private final class PDFTeammateBundleToken {}
