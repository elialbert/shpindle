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

    @Test func insetsFollowNavigatorByVerticalSizeClass() {
        let c = ReaderMarginInfo.contentInsets(isCompactHeight: true, safeTop: 0, safeBottom: 21)
        #expect(c.top == 34 && c.bottom == 34)
        let r = ReaderMarginInfo.contentInsets(isCompactHeight: false, safeTop: 0, safeBottom: 0)
        #expect(r.top == 62 && r.bottom == 62)
    }

    @Test func insetsRaisedBySafeArea() {
        let r = ReaderMarginInfo.contentInsets(isCompactHeight: false, safeTop: 70, safeBottom: 80)
        #expect(r.top == 70 && r.bottom == 80)
    }

    @Test(arguments: [true, false], [0.0, 21, 59, 80])
    func labelsStayInsideMargins(compact: Bool, safe: Double) {
        let i = ReaderMarginInfo.contentInsets(isCompactHeight: compact, safeTop: safe, safeBottom: safe)
        let top = ReaderMarginInfo.clockTopPadding(contentTop: i.top)
        let bottom = ReaderMarginInfo.percentBottomPadding(contentBottom: i.bottom)
        #expect(top >= 0 && top + ReaderMarginInfo.labelHeight <= i.top)
        #expect(bottom >= 0 && bottom + ReaderMarginInfo.labelHeight <= i.bottom)
    }
}
