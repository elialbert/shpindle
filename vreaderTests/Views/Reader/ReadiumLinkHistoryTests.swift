import Testing
import ReadiumShared
@testable import vreader

@MainActor
struct ReadiumLinkHistoryTests {
    private func locator(_ href: String, progression: Double) -> ReadiumShared.Locator {
        .init(href: AnyURL(string: href)!, mediaType: .xhtml,
              locations: .init(progression: progression))
    }

    @Test func traversalPreservesExactLocatorsAndNewJumpClearsForward() {
        let start = locator("chapter.xhtml", progression: 0.42)
        let note = locator("chapter.xhtml", progression: 0.81)
        var history = ReadiumLinkHistory()
        history.recordJump(from: start)
        #expect(history.pop(.back) == start)
        history.recordDeparture(from: note, moving: .back)
        #expect(history.pop(.forward) == note)
        history.recordDeparture(from: start, moving: .forward)
        #expect(history.pop(.back) == start)
        history.recordDeparture(from: note, moving: .back)
        history.recordJump(from: start)
        #expect(history.pop(.forward) == nil)
    }

    @Test func evictsOnlyOldestEntries() {
        let old = locator("old.xhtml", progression: 0)
        let recent = locator("recent.xhtml", progression: 0.5)
        var history = ReadiumLinkHistory()
        history.recordJump(from: old)
        for _ in 0..<50 { history.recordJump(from: recent) }
        for _ in 0..<50 { #expect(history.pop(.back) == recent) }
        #expect(history.pop(.back) == nil)
    }

    @Test(arguments: [ReadiumJumpSource.link, .contents, .scrubber, .other])
    func routesOnlyEligibleJumps(source: ReadiumJumpSource) async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("chapter.xhtml", progression: 0.4)
        let other = locator("other.xhtml", progression: 0.1)
        let sameResource = locator("chapter.xhtml", progression: 0.8)
        #expect(await router.jump(from: start, to: sameResource, source: source) { true })
        #expect(router.canGoBack == (source == .link || source == .contents))
        router.reset()
        #expect(await router.jump(from: start, to: other, source: source) { true })
        #expect(router.canGoBack == (source != .other))
    }

    @Test func skipsMissingEntriesAndPreservesHistoryWhenNavigationFails() async {
        let router = ReadiumLinkHistoryRouter()
        let start = locator("chapter.xhtml", progression: 0.42)
        let missing = locator("missing.xhtml", progression: 0)
        let end = locator("end.xhtml", progression: 0.1)
        _ = await router.jump(from: start, to: missing, source: .link) { true }
        _ = await router.jump(from: missing, to: end, source: .link) { true }
        _ = await router.jump(from: end, to: start, source: .link) { false }

        await router.move(.back, from: end, resourceExists: { $0 != missing }) { target in
            #expect(target == start)
            return false
        }
        #expect(router.canGoBack)
        #expect(!router.canGoForward)
        await router.move(.back, from: end, resourceExists: { $0 != missing }) { target in
            #expect(target == start)
            return true
        }
        #expect(!router.canGoBack)
        #expect(router.canGoForward)
        router.reset()
        #expect(!router.canGoForward)
    }
}
