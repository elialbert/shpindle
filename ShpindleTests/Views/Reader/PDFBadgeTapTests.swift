// Purpose: Task 0166. A tap on a teammate's badge opens that teammate's card,
// even where the badge sits over text you highlighted too (fully shared) and
// your highlight's tolerance band would otherwise claim the tap. Drives the
// bridge coordinator's tap path with a real PDFView and both renderers.

#if canImport(UIKit)
import Testing
import PDFKit
import UIKit
@testable import Shpindle

@Suite("PDFViewBridge — teammate badge taps (0166)")
@MainActor
struct PDFBadgeTapTests {
    private static let member = TeamMember(id: "u2", initial: "S", colorSlot: 3)

    private struct Fixture {
        let pdfView: PDFView
        let window: UIWindow
        let coordinator: PDFViewBridge.Coordinator
        let own: PDFHighlightRenderer
        let team: PDFTeammateAnnotationRenderer
        let page: PDFPage
    }

    /// Two lines of text; the teammate's quote is on the second, so the badge
    /// above it sits over the first.
    private func makeFixture(ownOnFirstLine: Bool) throws -> Fixture {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let font = UIFont.systemFont(ofSize: 14)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Morning light over the old harbour wall" as NSString)
                .draw(at: CGPoint(x: 20, y: 100), withAttributes: [.font: font])
            ("quick brown fox jumps over the lazy dog" as NSString)
                .draw(at: CGPoint(x: 20, y: 118), withAttributes: [.font: font])
        }
        let document = try #require(PDFDocument(data: data))
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
        let pdfView = PDFView(frame: window.bounds)
        pdfView.displayMode = .singlePageContinuous
        pdfView.autoScales = true
        pdfView.document = document
        window.addSubview(pdfView)
        window.isHidden = false
        window.layoutIfNeeded()
        let page = try #require(document.page(at: 0))

        let team = PDFTeammateAnnotationRenderer()
        team.pdfView = pdfView
        team.setDisplays([TeammateAnnotationDisplay(
            annotation: TeammateAnnotation(
                id: "t1", userId: Self.member.id, kind: .highlight, quote: "quick brown fox",
                note: "Their note", href: nil, progression: nil, totalProgression: nil, page: 0,
                textBefore: nil, textAfter: nil),
            member: Self.member)])
        let teamLine = try #require(team.annotationMap["t1"]?.first { $0.type != "FreeText" }?.bounds)

        // Yours covers the teammate's text exactly (fully shared) and, optionally,
        // the line above it too, under the badge.
        var rects = [teamLine]
        if ownOnFirstLine {
            rects.append(CGRect(x: teamLine.minX - 10, y: teamLine.maxY + 1,
                                width: teamLine.width + 60, height: teamLine.height))
        }
        let pageBounds = page.bounds(for: .mediaBox)
        let record = HighlightRecord(
            highlightId: UUID(),
            locator: Locator(
                bookFingerprint: DocumentFingerprint(
                    contentSHA256: String(repeating: "c", count: 64), fileByteCount: 10, format: .pdf),
                href: nil, progression: nil, totalProgression: nil, cfi: nil, page: 0,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: "quick brown fox", textContextBefore: nil, textContextAfter: nil),
            anchor: .pdf(page: 0, rects: PDFAnnotationBridge.normalizeRects(rects, pageBounds: pageBounds)),
            profileKey: "p", selectedText: "quick brown fox", color: "yellow", note: nil,
            createdAt: Date(), updatedAt: Date())
        let own = PDFHighlightRenderer()
        own.setDocument(document)
        own.apply(record: record)
        #expect(own.annotationMap[record.highlightId]?.isEmpty == false)

        let coordinator = PDFViewBridge.Coordinator()
        coordinator.pdfView = pdfView
        coordinator.highlightRenderer = own
        coordinator.teammateRenderer = team
        return Fixture(pdfView: pdfView, window: window, coordinator: coordinator, own: own,
                       team: team, page: page)
    }

    /// What a tap posted, kept as plain values.
    enum Posted: Sendable, Equatable {
        case teammateCard(String)
        case yourCard
        case overlap(authors: [String])
        case content
    }

    @MainActor final class PostLog {
        var items: [Posted] = []
    }

    private func tap(_ fixture: Fixture, atPagePoint point: CGPoint) -> [Posted] {
        let log = PostLog()
        let names: [Notification.Name] = [
            .teammateAnnotationTapped, .readerHighlightTapped, .annotationOverlapTapped, .readerContentTapped,
            .readerNextPage, .readerPreviousPage,
        ]
        let tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                let item: Posted
                if let event = note.object as? TeammateAnnotationTapEvent {
                    item = .teammateCard(event.annotationId)
                } else if let event = note.object as? AnnotationOverlapEvent {
                    item = .overlap(authors: event.entries.map(\.authorLabel))
                } else if note.name == .readerHighlightTapped {
                    item = .yourCard
                } else {
                    item = .content
                }
                MainActor.assumeIsolated { log.items.append(item) }
            }
        }
        defer { tokens.forEach(NotificationCenter.default.removeObserver) }
        let location = fixture.pdfView.convert(point, from: fixture.page)
        fixture.coordinator.handleTap(at: location, now: 0)
        return log.items
    }

    private func badge(_ fixture: Fixture) throws -> CGRect {
        try #require(fixture.team.badgeMap["t1"]?.bounds)
    }

    // Task 0250: the bridge's own tap path, with the app no longer active.
    @Test func aPageTapWhileTheAppIsNotActiveDoesNothing() throws {
        let fixture = try makeFixture(ownOnFirstLine: false)
        defer { fixture.window.isHidden = true }
        let realState = ReaderTapZoneRouter.appState
        defer { ReaderTapZoneRouter.appState = realState }
        fixture.coordinator.pagedLayout = .paged
        let blank = CGPoint(x: 20, y: 30) // no text, highlight or badge there

        ReaderTapZoneRouter.appState = { .inactive }
        #expect(tap(fixture, atPagePoint: blank) == [])
        ReaderTapZoneRouter.appState = { .active }
        #expect(tap(fixture, atPagePoint: blank) == [.content])
    }

    @Test func badgeOverFullySharedTextOpensTheTeammatesCard() throws {
        let fixture = try makeFixture(ownOnFirstLine: false)
        defer { fixture.window.isHidden = true }
        let badge = try badge(fixture)
        let posted = tap(fixture, atPagePoint: CGPoint(x: badge.midX, y: badge.midY))
        #expect(posted == [.teammateCard("t1")], "not your card from its tolerance band, not a list")
    }

    @Test func badgeOverYourHighlightOnTheLineAboveOpensTheTeammatesCard() throws {
        let fixture = try makeFixture(ownOnFirstLine: true)
        defer { fixture.window.isHidden = true }
        let badge = try badge(fixture)
        let posted = tap(fixture, atPagePoint: CGPoint(x: badge.midX, y: badge.midY))
        #expect(posted == [.teammateCard("t1")], "the badge is one teammate's, not a list")
    }

    @Test func sharedTextBesideTheBadgeStillListsBoth() throws {
        let fixture = try makeFixture(ownOnFirstLine: false)
        defer { fixture.window.isHidden = true }
        let line = try #require(fixture.team.annotationMap["t1"]?.first { $0.type != "FreeText" }?.bounds)
        let posted = tap(fixture, atPagePoint: CGPoint(x: line.maxX - 4, y: line.midY))
        #expect(posted.count == 1)
        guard case .overlap(let authors) = posted.first else {
            Issue.record("expected the overlap list, got \(posted)")
            return
        }
        #expect(authors.count == 2 && authors.first == "You")
    }
}
#endif
