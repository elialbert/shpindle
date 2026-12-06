import Testing
import Foundation
@testable import vreader

@Suite("ReaderMarginInfo") @MainActor struct ReaderMarginInfoTests {
    private func makeStore() -> ReaderSettingsStore {
        ReaderSettingsStore(defaults: UserDefaults(suiteName: "RMI-\(UUID().uuidString)")!)
    }

    @Test func bothItemsDefaultOn() {
        let s = makeStore()
        #expect(s.showMarginPercent)
        #expect(s.showMarginClock)
    }

    @Test func togglesPersist() {
        let name = "RMI-persist-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let s = ReaderSettingsStore(defaults: d)
        s.showMarginPercent = false
        s.showMarginClock = false
        let reloaded = ReaderSettingsStore(defaults: d)
        #expect(!reloaded.showMarginPercent)
        #expect(!reloaded.showMarginClock)
    }

    @Test(arguments: [(0.0, "0%"), (0.004, "0%"), (0.005, "1%"), (0.426, "43%"), (1.0, "100%"),
                      (-0.5, "0%"), (1.7, "100%"), (Double.nan, "0%")])
    func percentFormatting(input: Double, expected: String) {
        #expect(ReaderMarginInfo.percentText(input) == expected)
    }

    @Test func clockFormatsInGivenLocaleAndZone() {
        let date = Date(timeIntervalSince1970: 0) // 00:00 UTC
        let text = ReaderMarginInfo.timeText(
            date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(text.contains("12:00"))
    }
}
