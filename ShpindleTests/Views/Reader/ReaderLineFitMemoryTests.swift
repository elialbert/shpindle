// Task 0081: a remembered line fit belongs to the typography it was measured under.

#if canImport(UIKit)
import Testing
import Foundation
import ReadiumNavigator
@testable import Shpindle

@Suite("ReaderLineFitMemory")
struct ReaderLineFitMemoryTests {
    private func defaults() -> UserDefaults {
        let name = "ReaderLineFitMemoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func prefs(size: Double = 1.0, theme: Theme = .light) -> EPUBPreferences {
        EPUBPreferences(fontSize: size, theme: theme)
    }

    @Test func remembersAValidZeroFit() {
        let store = defaults()
        ReaderLineFitMemory.remember(0, book: "a", signature: "s", in: store)
        #expect(ReaderLineFitMemory.recall(book: "a", signature: "s", in: store) == 0)
    }

    @Test func signatureIgnoresPaintOnlyChanges() {
        var dark = prefs(theme: .dark)
        dark.textColor = Color(hex: "#ffffff")
        dark.backgroundColor = Color(hex: "#000000")
        #expect(ReaderLineFitMemory.signature(of: dark) == ReaderLineFitMemory.signature(of: prefs()))
    }

    @Test func signatureChangesWithLayout() {
        #expect(ReaderLineFitMemory.signature(of: prefs(size: 1.0)) != ReaderLineFitMemory.signature(of: prefs(size: 1.2)))
        var spaced = prefs()
        spaced.lineHeight = 1.8
        #expect(ReaderLineFitMemory.signature(of: spaced) != ReaderLineFitMemory.signature(of: prefs()))
    }

    @Test func fitIsRecalledOnlyForItsTypography() {
        let store = defaults()
        let small = ReaderLineFitMemory.signature(of: prefs(size: 1.0))
        let large = ReaderLineFitMemory.signature(of: prefs(size: 1.4))
        ReaderLineFitMemory.remember(7, book: "b", signature: small, in: store)
        ReaderLineFitMemory.remember(11, book: "b", signature: large, in: store)
        #expect(ReaderLineFitMemory.recall(book: "b", signature: small, in: store) == 7)
        #expect(ReaderLineFitMemory.recall(book: "b", signature: large, in: store) == 11)
        // Going back to a size seen before finds its fit again.
        #expect(ReaderLineFitMemory.recall(book: "b", signature: small, in: store) == 7)
    }

    @Test func otherBookWithSameTypographyIsUsedWhenThisOneIsNew() {
        let store = defaults()
        ReaderLineFitMemory.remember(9, book: "a", signature: "s", in: store)
        #expect(ReaderLineFitMemory.recall(book: "b", signature: "s", in: store) == 9)
        #expect(ReaderLineFitMemory.recall(book: "b", signature: "other", in: store) == nil)
    }

    @Test func rememberWithoutSignatureLeavesLegacyKeysOutOfTheIndex() {
        let store = defaults()
        ReaderLineFitMemory.remember(5, book: "b", signature: nil, in: store)
        #expect(store.stringArray(forKey: "readerLineFitIndex") == nil)
        #expect(store.object(forKey: ReaderLineFitMemory.key(book: "b", signature: nil)) == nil)
    }

    @Test func unusableValuesAreIgnored() {
        let store = defaults()
        store.set(500.0, forKey: ReaderLineFitMemory.key(book: "b", signature: "s"))
        #expect(ReaderLineFitMemory.recall(book: "b", signature: "s", in: store) == nil)
    }

    @Test func oldestEntriesAreDroppedPastCapacity() {
        let store = defaults()
        for i in 0..<(ReaderLineFitMemory.capacity + 5) {
            ReaderLineFitMemory.remember(Double(i + 1), book: "b", signature: "s\(i)", in: store)
        }
        #expect(ReaderLineFitMemory.recall(book: "b", signature: "s0", in: store) == nil)
        let last = ReaderLineFitMemory.capacity + 4
        #expect(ReaderLineFitMemory.recall(book: "b", signature: "s\(last)", in: store) == Double(last + 1))
    }
}
#endif
