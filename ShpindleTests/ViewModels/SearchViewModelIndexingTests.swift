// Purpose: SearchViewModel while the book is still indexing (0232): the query
// waits, the sheet shows "Indexing book…" not "No results", and the query runs
// when indexing finishes. A stale search must not flip the sheet to empty.

import Testing
import Foundation
@testable import Shpindle

@Suite("SearchViewModel — indexing state")
struct SearchViewModelIndexingTests {

    private static let testFP = DocumentFingerprint(
        contentSHA256: "aabbccdd00112233aabbccdd00112233aabbccdd00112233aabbccdd00112233",
        fileByteCount: 1024,
        format: .txt
    )

    private static func makeResults(count: Int) -> [SearchResult] {
        let locator = Locator(
            bookFingerprint: testFP,
            href: nil, progression: nil, totalProgression: nil, cfi: nil,
            page: nil, charOffsetUTF16: 0,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        return (0..<count).map {
            SearchResult(
                id: "test:unit:\($0):0", snippet: "Result \($0)",
                locator: locator, sourceContext: "Section \($0 + 1)"
            )
        }
    }

    @MainActor
    private func makeVM(
        _ stub: StubSearchService, _ clock: ManualSleeper
    ) -> SearchViewModel {
        SearchViewModel(
            searchService: stub,
            bookFingerprint: Self.testFP,
            debounceInterval: .milliseconds(10),
            sleep: clock.sleep
        )
    }

    @Test @MainActor func queryTypedWhileIndexingWaitsThenRunsWhenIndexingFinishes() async {
        let stub = StubSearchService()
        let clock = ManualSleeper()
        await stub.setStubPage(SearchResultPage(
            results: Self.makeResults(count: 2), page: 0, hasMore: false, totalEstimate: 2
        ))
        let vm = makeVM(stub, clock)
        vm.setIndexing(true)

        vm.query = "darcy"
        await clock.waitUntilSleeping()
        await clock.fireAll()
        // Give the (held) search a chance to wrongly run.
        for _ in 0..<5 { await Task.yield() }

        #expect(await stub.searchCallCount == 0)
        #expect(vm.isIndexing)
        #expect(!vm.noResultsFound)
        #expect(vm.results.isEmpty)

        vm.setIndexing(false)
        await pollUntil { !vm.results.isEmpty }

        #expect(vm.results.count == 2)
        #expect(!vm.isIndexing)
        #expect(await stub.searchCallCount == 1)
    }

    @Test @MainActor func indexingFinishingWithAnEmptyQueryRunsNoSearch() async {
        let stub = StubSearchService()
        let vm = makeVM(stub, ManualSleeper())
        vm.setIndexing(true)
        vm.setIndexing(false)
        for _ in 0..<5 { await Task.yield() }
        #expect(await stub.searchCallCount == 0)
    }

    @Test @MainActor func indexedBookWithNoMatchStillShowsNoResults() async {
        let stub = StubSearchService()
        let clock = ManualSleeper()
        let vm = makeVM(stub, clock)
        vm.setIndexing(true)
        vm.setIndexing(false)

        vm.query = "zzz"
        await clock.waitUntilSleeping()
        await clock.fireAll()
        await pollUntil { vm.noResultsFound }
        #expect(vm.noResultsFound)
    }

    @Test @MainActor func contentStateShowsIndexingNotNoResults() {
        let state = SearchView.contentState(
            isSearching: false, resultsEmpty: true,
            noResultsFound: false, query: "darcy", isIndexing: true
        )
        #expect(state == .indexing)
        // An empty query keeps the prompt.
        let prompt = SearchView.contentState(
            isSearching: false, resultsEmpty: true,
            noResultsFound: false, query: "", isIndexing: true
        )
        #expect(prompt == .prompt)
    }

    @Test @MainActor func typingANewQueryDoesNotFlashNoResultsOrClearResults() async {
        let stub = StubSearchService()
        let clock = ManualSleeper()
        await stub.setStubPage(SearchResultPage(
            results: Self.makeResults(count: 3), page: 0, hasMore: false, totalEstimate: 3
        ))
        let vm = makeVM(stub, clock)
        vm.query = "a"
        await clock.waitUntilSleeping()
        await clock.fireAll()
        await pollUntil { vm.results.count == 3 }

        // A new query: until its search lands the old results stay and
        // "No results" never shows.
        vm.query = "ab"
        #expect(!vm.noResultsFound)
        #expect(vm.results.count == 3)
        await clock.waitUntilSleeping()
        await clock.fireAll()
        await pollUntil { vm.resultsQuery == "ab" }
        #expect(vm.results.count == 3)
        #expect(!vm.noResultsFound)
    }
}
