import Testing
import Foundation
@testable import vreader

@MainActor
struct SearchViewModelHistoryTests {
    private static let fp = DocumentFingerprint(contentSHA256: String(repeating: "a", count: 64), fileByteCount: 10, format: .epub)

    private func makeVM(_ d: UserDefaults) -> SearchViewModel {
        SearchViewModel(searchService: StubSearchService(), bookFingerprint: Self.fp,
                        debounceInterval: .milliseconds(10), historyDefaults: d)
    }
    private func defaults() -> UserDefaults {
        let n = "SVMHistory.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: n)!
        d.removePersistentDomain(forName: n)
        return d
    }

    @Test func typingDoesNotRecordButSubmitDoes() {
        let d = defaults()
        let vm = makeVM(d)
        vm.query = "f"; vm.query = "fo"; vm.query = "foo"
        #expect(vm.recentSearches.isEmpty)
        vm.recordCurrentQuery()
        #expect(vm.recentSearches == ["foo"])
        #expect(makeVM(d).recentSearches == ["foo"]) // persisted
    }

    @Test func useRecentFillsFieldAndSearches() async throws {
        let d = defaults()
        let vm = makeVM(d)
        vm.query = "foo"; vm.recordCurrentQuery(); vm.query = ""
        vm.useRecentSearch("foo")
        #expect(vm.query == "foo")
        #expect(vm.recentSearches == ["foo"])
    }

    @Test func removeAndClear() {
        let vm = makeVM(defaults())
        vm.query = "a"; vm.recordCurrentQuery()
        vm.query = "b"; vm.recordCurrentQuery()
        vm.removeRecentSearch("a")
        #expect(vm.recentSearches == ["b"])
        vm.clearRecentSearches()
        #expect(vm.recentSearches.isEmpty)
    }
}
