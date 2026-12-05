import ReadiumShared
import Testing
@testable import vreader

@Suite("Readium bottom-chrome progress")
struct ReadiumBottomChromeSeekTests {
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
        #expect(ReadiumBottomChromeSeek.percentage(0.56) == "56%")

        let landed = target.copy(locations: { $0.totalProgression = 0.554 })
        let page = ReadiumBottomChromeSeek.progress(from: landed, previous: 0)
        #expect(ReadiumBottomChromeSeek.percentage(page) == "55%")
        let next = landed.copy(locations: { $0.totalProgression = 0.573 })
        #expect(ReadiumBottomChromeSeek.percentage(
            ReadiumBottomChromeSeek.progress(from: next, previous: page)) == "57%")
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
