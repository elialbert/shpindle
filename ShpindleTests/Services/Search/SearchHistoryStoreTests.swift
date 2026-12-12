import Testing
import Foundation
@testable import Shpindle

struct SearchHistoryStoreTests {
    private func makeDefaults() -> UserDefaults {
        let name = "SearchHistoryStoreTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func recordsNewestFirstAndTrims() {
        let s = SearchHistoryStore(defaults: makeDefaults(), bookKey: "a")
        s.record("  foo ")
        s.record("bar")
        #expect(s.entries() == ["bar", "foo"])
    }

    @Test func ignoresEmptyAndWhitespace() {
        let s = SearchHistoryStore(defaults: makeDefaults(), bookKey: "a")
        s.record("")
        s.record("   \n")
        #expect(s.entries().isEmpty)
    }

    @Test func dedupesCaseInsensitivelyMovingToTop() {
        let s = SearchHistoryStore(defaults: makeDefaults(), bookKey: "a")
        s.record("foo"); s.record("bar"); s.record("FOO")
        #expect(s.entries() == ["FOO", "bar"])
    }

    @Test func capsAtTen() {
        let s = SearchHistoryStore(defaults: makeDefaults(), bookKey: "a")
        for i in 0..<15 { s.record("q\(i)") }
        #expect(s.entries().count == 10)
        #expect(s.entries().first == "q14")
        #expect(s.entries().last == "q5")
    }

    @Test func removeAndClear() {
        let s = SearchHistoryStore(defaults: makeDefaults(), bookKey: "a")
        s.record("a"); s.record("b")
        s.remove("A")
        #expect(s.entries() == ["b"])
        s.clear()
        #expect(s.entries().isEmpty)
    }

    @Test func keyedPerBook() {
        let d = makeDefaults()
        let a = SearchHistoryStore(defaults: d, bookKey: "a")
        let b = SearchHistoryStore(defaults: d, bookKey: "b")
        a.record("foo")
        #expect(b.entries().isEmpty)
        #expect(a.entries() == ["foo"])
    }

    @Test func boundsQueryLength() {
        let s = SearchHistoryStore(defaults: makeDefaults(), bookKey: "a")
        s.record(String(repeating: "x", count: 5000))
        #expect(s.entries().first?.count == SearchHistoryStore.maxQueryLength)
    }
}
