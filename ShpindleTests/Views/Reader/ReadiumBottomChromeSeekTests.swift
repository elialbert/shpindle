import ReadiumShared
import SwiftUI
import Testing
import UIKit
@testable import Shpindle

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
        state.didStartJump(second)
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
        state.didStartJump(second)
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
        state.didStartJump(request)
        state.didRelocate(href: "page15.xhtml")
        #expect(state.previewProgress == nil)
    }

    @Test func goToPageKeepsTheRequestedLabelUntilTheNextTurn() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request, targetHref: "c.xhtml", pinsLabel: true)
        state.didStartJump(request)
        state.didRelocate(href: "c.xhtml", progress: 0.49)
        #expect(state.previewProgress == nil)
        #expect(state.pinnedLabelFraction == 0.50)
        state.didRelocate(href: "c.xhtml", progress: 0.49)  // Same landing again.
        #expect(state.pinnedLabelFraction == 0.50)
        state.didRelocate(href: "c.xhtml", progress: 0.52)  // User turned a page.
        #expect(state.pinnedLabelFraction == nil)
    }

    @Test func scrubberReleaseAndNewDragDoNotPinOrKeepThePin() throws {
        var state = ReaderProgressSeekState()
        let scrubOpt = state.handle(.released(0.30))
        let scrub = try #require(scrubOpt)
        state.beginNavigation(scrub, targetHref: "c.xhtml")
        state.didStartJump(scrub)
        state.didRelocate(href: "c.xhtml", progress: 0.31)
        #expect(state.pinnedLabelFraction == nil)

        let jumpOpt = state.handle(.released(0.50))
        let jump = try #require(jumpOpt)
        state.beginNavigation(jump, targetHref: "c.xhtml", pinsLabel: true)
        state.didStartJump(jump)
        state.didRelocate(href: "c.xhtml", progress: 0.49)
        #expect(state.pinnedLabelFraction == 0.50)
        _ = state.handle(.dragged(0.6))
        #expect(state.pinnedLabelFraction == nil)
    }

    @Test func goToPageLandingWithoutRelocationPinsAgainstCurrentProgress() throws {
        var state = ReaderProgressSeekState()
        let requestOpt = state.handle(.released(0.50))
        let request = try #require(requestOpt)
        state.beginNavigation(request, targetHref: "c.xhtml", pinsLabel: true)
        state.didStartJump(request)
        state.didLandWithoutRelocation(request, progress: 0.49)
        #expect(state.pinnedLabelFraction == 0.50)
        state.noteProgress(0.49)
        #expect(state.pinnedLabelFraction == 0.50)
        state.noteProgress(0.47)
        #expect(state.pinnedLabelFraction == nil)
    }

    private static let spreadBook: [(href: String, page: String?)] = [
        ("cover.xhtml", "center"), ("p1.xhtml", "left"), ("p2.xhtml", "right"),
        ("p3.xhtml", "left"), ("p4.xhtml", "right"),
    ]

    @Test func spreadPartnerRelocationEndsHold() throws {
        // Jump to the right page of a spread; Readium reports the left page.
        let partner = ReadiumBottomChromeSeek.spreadPartner(
            of: "p2.xhtml", in: Self.spreadBook, isFixedLayout: true, isTwoPageLayout: true, isRTL: false)
        #expect(partner == "p1.xhtml")
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request, targetHref: "p2.xhtml", alsoHrefs: partner.map { [$0] } ?? [])
        state.didStartJump(request)
        state.didRelocate(href: "p1.xhtml")
        #expect(state.previewProgress == nil)
    }

    @Test func pagesOutsideTheSpreadDoNotEndHold() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        let partner = ReadiumBottomChromeSeek.spreadPartner(
            of: "p2.xhtml", in: Self.spreadBook, isFixedLayout: true, isTwoPageLayout: true, isRTL: false)
        state.beginNavigation(request, targetHref: "p2.xhtml", alsoHrefs: partner.map { [$0] } ?? [])
        state.didStartJump(request)
        state.didRelocate(href: "p3.xhtml")  // The next spread's left page.
        #expect(state.previewProgress == 0.50)
    }

    private static func partner(
        _ href: String, _ pages: [(href: String, page: String?)], fixed: Bool = true,
        twoPage: Bool = true, rtl: Bool = false
    ) -> String? {
        ReadiumBottomChromeSeek.spreadPartner(
            of: href, in: pages, isFixedLayout: fixed, isTwoPageLayout: twoPage, isRTL: rtl)
    }

    @Test func partnerResolution() {
        #expect(Self.partner("p1.xhtml", Self.spreadBook) == "p2.xhtml")
        #expect(Self.partner("p2.xhtml", Self.spreadBook) == "p1.xhtml")
        #expect(Self.partner("p3.xhtml", Self.spreadBook) == "p4.xhtml")
        #expect(Self.partner("cover.xhtml", Self.spreadBook) == nil)
        #expect(Self.partner("p2.xhtml", Self.spreadBook, fixed: false) == nil)
        #expect(Self.partner("zzz", Self.spreadBook) == nil)
    }

    @Test func singlePagePresentationHasNoPartner() {
        #expect(Self.partner("p1.xhtml", Self.spreadBook, twoPage: false) == nil)
        #expect(Self.partner("p2.xhtml", Self.spreadBook, twoPage: false) == nil)
    }

    @Test func rtlPairsTheOtherWay() {
        let book: [(href: String, page: String?)] = [
            ("r1", "right"), ("l2", "left"), ("r3", "right"), ("l4", "left"),
        ]
        #expect(Self.partner("l2", book, rtl: true) == "r1")
        #expect(Self.partner("r1", book, rtl: true) == "l2")
        // The next spread's right page must not be accepted.
        #expect(Self.partner("l2", book, rtl: true) != "r3")
        #expect(Self.partner("r3", book, rtl: true) == "l4")
    }

    @Test func missingHintsUseReadiumDefaults() {
        // No hints at all: the first page is centered, the rest pair left/right.
        let ltr: [(href: String, page: String?)] = [("a", nil), ("b", nil), ("c", nil), ("d", nil)]
        #expect(Self.partner("a", ltr) == nil)
        #expect(Self.partner("b", ltr) == "c")
        #expect(Self.partner("d", ltr) == nil)
        #expect(Self.partner("b", ltr, rtl: true) == "c")
        #expect(Self.partner("c", ltr, rtl: true) == "b")
    }

    @Test func unknownHrefEndsHoldAsBefore() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request)
        state.didStartJump(request)
        state.didRelocate()
        #expect(state.previewProgress == nil)
    }

    @Test func supersededJumpsLateReportInSameChapterCannotEndNewerHold() throws {
        // Both jumps land in the same resource, so the href cannot tell them
        // apart: the newer hold only ends once its own jump has started.
        var state = ReaderProgressSeekState()
        let firstRelease = state.handle(.released(0.40))
        let first = try #require(firstRelease)
        state.beginNavigation(first, targetHref: "ch.xhtml")
        state.didStartJump(first)
        let secondRelease = state.handle(.released(0.45))
        let second = try #require(secondRelease)
        state.beginNavigation(second, targetHref: "ch.xhtml")
        state.didStartJump(first)  // The superseded jump cannot arm the newer one.
        state.didRelocate(href: "ch.xhtml")  // Late report from the first jump.
        state.finish(first)  // ...and its late completion.
        #expect(state.previewProgress == 0.45)
        state.didStartJump(second)
        state.didRelocate(href: "ch.xhtml")
        #expect(state.previewProgress == nil)
    }

    @Test func staleReportDeliveredAfterTheNewerJumpStartsKeepsTheHold() throws {
        // Readium checks for idle before computing a location, not before
        // delivering it: jump A's report can arrive after jump B started.
        var state = ReaderProgressSeekState()
        let firstRelease = state.handle(.released(0.40))
        let first = try #require(firstRelease)
        state.beginNavigation(first, targetHref: "ch.xhtml", targetProgression: 0.2)
        state.didStartJump(first)
        let secondRelease = state.handle(.released(0.45))
        let second = try #require(secondRelease)
        state.beginNavigation(second, targetHref: "ch.xhtml", targetProgression: 0.6)
        state.didStartJump(second)
        state.didRelocate(href: "ch.xhtml", visible: ["ch.xhtml": 0.18...0.24])  // A's page.
        #expect(state.previewProgress == 0.45)
        state.didRelocate(href: "ch.xhtml", visible: ["ch.xhtml": 0.58...0.64])  // B's page.
        #expect(state.previewProgress == nil)
    }

    @Test func landingMustShowTheTargetWhenTheViewportIsKnown() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        let partner = ReadiumBottomChromeSeek.spreadPartner(
            of: "p2.xhtml", in: Self.spreadBook, isFixedLayout: true, isTwoPageLayout: true, isRTL: false)
        state.beginNavigation(
            request, targetHref: "p2.xhtml", targetProgression: 0, alsoHrefs: partner.map { [$0] } ?? [])
        state.didStartJump(request)
        state.didRelocate(href: "p1.xhtml", visible: ["p1.xhtml": 0...1])  // p2 not on screen.
        #expect(state.previewProgress == 0.50)
        state.didRelocate(href: "p1.xhtml", visible: ["p1.xhtml": 0...1, "p2.xhtml": 0...1])
        #expect(state.previewProgress == nil)
    }

    @Test func relocationBeforeTheJumpStartsKeepsTheHold() throws {
        var state = ReaderProgressSeekState()
        let release = state.handle(.released(0.50))
        let request = try #require(release)
        state.beginNavigation(request)
        state.didRelocate()
        #expect(state.previewProgress == 0.50)
        state.finish(request)  // The seek task's fallback still clears it.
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

/// A slider drag writes the preview on every 1% step; only the bottom chrome
/// may re-render for it, not the view that hosts the reader.
@MainActor @Suite(.serialized)
struct ReaderProgressSeekModelIsolationTests {
    final class Counter { var host = 0; var chrome = 0 }

    /// Renders next to the overlay and reads the preview the way it does, so
    /// each count proves a render pass for the latest drag tick has happened.
    private struct ChromeProbe: View {
        let seek: ReaderProgressSeekModel
        let counter: Counter

        var body: some View {
            counter.chrome += 1
            return Text(seek.state.previewProgress.map { "\($0)" } ?? "-")
        }
    }

    private struct Host: View {
        let seek: ReaderProgressSeekModel
        let counter: Counter
        let readsPreview: Bool

        var body: some View {
            counter.host += 1
            if readsPreview { _ = seek.state.previewProgress }
            return VStack {
                ChromeProbe(seek: seek, counter: counter)
                ReadiumBottomChromeOverlay(
                    theme: .paper, readingProgress: 0.2, hasReadingLocation: true,
                    chapterTitle: "One", pageMap: nil, seek: seek, onSeek: { _ in },
                    bookFingerprintKey: "isolation-test", linkHistory: ReadiumLinkHistoryRouter(),
                    onHistoryMove: { _ in })
            }
        }
    }

    /// Polls a condition instead of guessing how long a render takes.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            #expect(ContinuousClock.now < deadline, "timed out waiting for a render")
            guard ContinuousClock.now < deadline else { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func hostBodiesDuringDrag(readsPreview: Bool) async throws -> Int {
        let seek = ReaderProgressSeekModel()
        let counter = Counter()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 300)
        window.rootViewController = UIHostingController(
            rootView: Host(seek: seek, counter: counter, readsPreview: readsPreview))
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await waitUntil { counter.host > 0 && counter.chrome > 0 }
        let before = counter.host
        for fraction in [0.3, 0.31, 0.32, 0.33, 0.34] {
            let renders = counter.chrome
            _ = seek.state.handle(.dragged(fraction))
            try await waitUntil { counter.chrome > renders }
        }
        return counter.host - before
    }

    @Test func dragTicksDoNotReRenderTheHost() async throws {
        #expect(try await hostBodiesDuringDrag(readsPreview: false) == 0)
    }

    /// Control: a host that reads the preview re-renders on every tick, so the
    /// counter above would have caught a regression.
    @Test func hostReadingThePreviewWouldReRender() async throws {
        #expect(try await hostBodiesDuringDrag(readsPreview: true) >= 5)
    }
}

/// Task 0114: a PDF scrubber drag moves only the preview, which only the PDF
/// chrome reads; the container (and the PDFView bridge under it) must not
/// re-render per tick.
@MainActor @Suite(.serialized)
struct PDFBottomChromeIsolationTests {
    final class Counter { var host = 0; var chrome = 0 }

    private struct Probe: View {
        let preview: ReaderScrubPreviewModel
        let counter: Counter

        var body: some View {
            counter.chrome += 1
            return Text(preview.progress.map { "\($0)" } ?? "-")
        }
    }

    private struct Host: View {
        let preview: ReaderScrubPreviewModel
        let counter: Counter
        let readsPreview: Bool

        var body: some View {
            counter.host += 1
            if readsPreview { _ = preview.progress }
            return VStack {
                Probe(preview: preview, counter: counter)
                PDFBottomChromeOverlay(
                    theme: .paper, readingProgress: 0.1, currentPageIndex: 3, totalPages: 40,
                    preview: preview, onSeek: { _ in }, bookFingerprintKey: "pdf-isolation-test",
                    jumpHistory: PDFJumpHistory(), onHistoryMove: { _ in })
            }
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            #expect(ContinuousClock.now < deadline, "timed out waiting for a render")
            guard ContinuousClock.now < deadline else { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func hostBodiesDuringDrag(readsPreview: Bool) async throws -> Int {
        let preview = ReaderScrubPreviewModel()
        let counter = Counter()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 300)
        window.rootViewController = UIHostingController(
            rootView: Host(preview: preview, counter: counter, readsPreview: readsPreview))
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await waitUntil { counter.host > 0 && counter.chrome > 0 }
        let before = counter.host
        for page in 10..<15 {
            let renders = counter.chrome
            preview.progress = Double(page) / 39
            try await waitUntil { counter.chrome > renders }
        }
        return counter.host - before
    }

    @Test func dragTicksDoNotReRenderTheContainer() async throws {
        #expect(try await hostBodiesDuringDrag(readsPreview: false) == 0)
    }

    /// Control: proves the counter would catch a container that reads the preview.
    @Test func containerReadingThePreviewWouldReRender() async throws {
        #expect(try await hostBodiesDuringDrag(readsPreview: true) >= 5)
    }

    @Test func pagesLeftFollowsThePage() {
        #expect(PDFBottomChromeOverlay.pagesLeftReadout(currentPageIndex: 0, totalPages: 40) == "39 pages left in book")
        #expect(PDFBottomChromeOverlay.pagesLeftReadout(currentPageIndex: 38, totalPages: 40) == "1 page left in book")
        #expect(PDFBottomChromeOverlay.pagesLeftReadout(currentPageIndex: 39, totalPages: 40) == "0 pages left in book")
    }

    /// A 300-page PDF changes page within one percent: each step is published.
    @Test func steppedScrubberPublishesEveryStep() {
        let pageA = 99.0 / 299, pageB = 100.0 / 299
        #expect((pageA * 100).rounded() == (pageB * 100).rounded())
        #expect(!ReaderScrubPreview.shouldPublish(pageB, previous: pageA))
        #expect(ReaderScrubPreview.shouldPublish(pageB, previous: pageA, stepped: true))
        #expect(!ReaderScrubPreview.shouldPublish(pageB, previous: pageB, stepped: true))
    }
}
