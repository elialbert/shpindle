import ReadiumShared
import Testing
@testable import vreader

@Suite("Readium bottom-chrome progress")
struct ReadiumBottomChromeSeekTests {
    @Test(arguments: [
        (0.0, 0), (0.004, 0), (0.455, 46), (0.996, 100), (1.0, 100)
    ])
    func labelsRoundReadAndUseItsComplement(fraction: Double, read: Int) {
        let labels = ReadiumBottomChromeSeek.labels(fraction)
        #expect(labels.read == "\(read)%")
        #expect(labels.remaining == "\(100 - read)% left")
        #expect(labels.readAccessibility == "\(read) percent read")
        #expect(labels.remainingAccessibility == "\(100 - read) percent remaining")
    }

    @MainActor
    @Test func seekUsesBookProgressAndReadoutFollowsTheLandedPage() async throws {
        let shortChapter = ReadiumShared.Locator(
            href: AnyURL(string: "short.xhtml")!, mediaType: .xhtml,
            locations: .init(progression: 0, totalProgression: 0))
        let longChapter = ReadiumShared.Locator(
            href: AnyURL(string: "long.xhtml")!, mediaType: .xhtml,
            locations: .init(progression: 0, totalProgression: 0.2))
        var services = PublicationServicesBuilder()
        services.setPositionsServiceFactory { _ in
            PositionsFixture(chapters: [[shortChapter], [longChapter]])
        }
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Unequal chapters"),
                readingOrder: [
                    Link(href: "short.xhtml", mediaType: .xhtml),
                    Link(href: "long.xhtml", mediaType: .xhtml)
                ]),
            servicesBuilder: services
        )

        let target = try #require(await ReadiumBottomChromeSeek.target(
            fraction: 0.56, in: publication))
        #expect(target.href == longChapter.href)
        let progression = try #require(target.locations.progression)
        #expect(abs(progression - 0.45) < 1e-9)
        #expect(ReadiumBottomChromeSeek.labels(0.56).read == "56%")

        let landed = target.copy(locations: { $0.totalProgression = 0.554 })
        let page = ReadiumBottomChromeSeek.progress(from: landed, previous: 0)
        #expect(ReadiumBottomChromeSeek.labels(page).read == "55%")
        let next = landed.copy(locations: { $0.totalProgression = 0.573 })
        #expect(ReadiumBottomChromeSeek.labels(
            ReadiumBottomChromeSeek.progress(from: next, previous: page)).read == "57%")
        let withoutTotal = next.copy(locations: { $0.totalProgression = nil })
        #expect(ReadiumBottomChromeSeek.progress(from: withoutTotal, previous: page) == page)
    }

    @Test func visibilityGate() {
        #expect(ReadiumBottomChromeSeek.shouldShow(isChromeVisible: true, isReady: true, ttsIsIdle: true))
        #expect(!ReadiumBottomChromeSeek.shouldShow(isChromeVisible: false, isReady: true, ttsIsIdle: true))
        #expect(!ReadiumBottomChromeSeek.shouldShow(isChromeVisible: true, isReady: false, ttsIsIdle: true))
        #expect(!ReadiumBottomChromeSeek.shouldShow(isChromeVisible: true, isReady: true, ttsIsIdle: false))
    }

    private struct PositionsFixture: PositionsService {
        let chapters: [[ReadiumShared.Locator]]

        func positionsByReadingOrder() async -> ReadResult<[[ReadiumShared.Locator]]> {
            .success(chapters)
        }
    }
}

@Suite("Reader progress seek state")
struct ReaderProgressSeekStateTests {
    @Test func dragPreviewsAndOnlyReleasesRequestSeeks() throws {
        var state = ReaderProgressSeekState()

        for fraction in [0.3, 0.42, 0.56] {
            let dragRequest = state.handle(.dragged(fraction))
            #expect(dragRequest == nil)
            #expect(state.previewProgress == fraction)
        }

        let firstRelease = state.handle(.released(0.56))
        let first = try #require(firstRelease)
        #expect(first.fraction == 0.56)
        let endDragRequest = state.handle(.dragged(nil))
        #expect(endDragRequest == nil)
        #expect(state.previewProgress == 0.56)

        state.beginNavigation(first)
        let dragRequest = state.handle(.dragged(0.7))
        #expect(dragRequest == nil)
        let secondRelease = state.handle(.released(0.73))
        let second = try #require(secondRelease)
        #expect(second != first)
        state.didRelocate()  // The earlier jump may report after the newer release.
        state.finish(first)
        #expect(state.previewProgress == 0.73)

        state.beginNavigation(second)
        state.didRelocate()
        #expect(state.previewProgress == nil)
    }

    @Test func failedSeekAndInterruptedDragRestoreActualProgress() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.56))
        let request = try #require(release)
        state.beginNavigation(request)
        let dragRequest = state.handle(.dragged(0.7))
        #expect(dragRequest == nil)
        let endDragRequest = state.handle(.dragged(nil))
        #expect(endDragRequest == nil)
        #expect(state.previewProgress == 0.56)
        state.finish(request)
        #expect(state.previewProgress == nil)
    }

    @Test func staleRelocationCannotEndNewerHold() throws {
        var state = ReaderProgressSeekState()
        let firstRelease = state.handle(.released(0.20))
        let first = try #require(firstRelease)
        state.beginNavigation(first, targetHref: "a.xhtml")
        let secondRelease = state.handle(.released(0.70))
        let second = try #require(secondRelease)
        state.beginNavigation(second, targetHref: "b.xhtml")
        state.didRelocate(href: "a.xhtml")  // Late callback from the superseded jump.
        #expect(state.previewProgress == 0.70)
        state.didRelocate(href: "b.xhtml")
        #expect(state.previewProgress == nil)
    }

    @Test func pageSnappedLandingFarFromFingerStillEndsHold() throws {
        // A fixed-layout page can land well over 2% from the finger fraction.
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request, targetHref: "page15.xhtml")
        state.didRelocate(href: "page15.xhtml")
        #expect(state.previewProgress == nil)
    }

    private static let spreadBook: [(href: String, page: String?)] = [
        ("cover.xhtml", "center"), ("p1.xhtml", "left"), ("p2.xhtml", "right"),
        ("p3.xhtml", "left"), ("p4.xhtml", "right"),
    ]

    @Test func spreadPartnerRelocationEndsHold() throws {
        // Jump to the right page of a spread; Readium reports the left page.
        let partner = ReadiumBottomChromeSeek.spreadPartner(
            of: "p2.xhtml", in: Self.spreadBook, isFixedLayout: true)
        #expect(partner == "p1.xhtml")
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request, targetHref: "p2.xhtml", alsoHrefs: partner.map { [$0] } ?? [])
        state.didRelocate(href: "p1.xhtml")
        #expect(state.previewProgress == nil)
    }

    @Test func pagesOutsideTheSpreadDoNotEndHold() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        let partner = ReadiumBottomChromeSeek.spreadPartner(
            of: "p2.xhtml", in: Self.spreadBook, isFixedLayout: true)
        state.beginNavigation(request, targetHref: "p2.xhtml", alsoHrefs: partner.map { [$0] } ?? [])
        state.didRelocate(href: "p3.xhtml")  // The next spread's left page.
        #expect(state.previewProgress == 0.50)
    }

    @Test func partnerResolution() {
        let r = { (h: String, fixed: Bool) in
            ReadiumBottomChromeSeek.spreadPartner(of: h, in: Self.spreadBook, isFixedLayout: fixed)
        }
        #expect(r("p1.xhtml", true) == "p2.xhtml")
        #expect(r("p3.xhtml", true) == "p4.xhtml")
        #expect(r("cover.xhtml", true) == nil)
        #expect(r("p2.xhtml", false) == nil)
        #expect(r("zzz", true) == nil)
    }

    @Test func unknownHrefEndsHoldAsBefore() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request)
        state.didRelocate()
        #expect(state.previewProgress == nil)
    }
}

@Suite("Scrubber preview publishing")
struct ReaderScrubPreviewPublishTests {
    @Test func publishesOnlyWhenTheReadoutChanges() {
        #expect(!ReaderScrubPreview.shouldPublish(0.304, previous: 0.301))
        #expect(ReaderScrubPreview.shouldPublish(0.306, previous: 0.301))
        #expect(ReaderScrubPreview.shouldPublish(0.5, previous: nil))
    }
}
