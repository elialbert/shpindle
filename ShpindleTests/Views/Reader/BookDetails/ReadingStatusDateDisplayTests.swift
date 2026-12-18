// Purpose: Task 0235 — the reading-status dates read as a medium date in the
// reader's locale, not the raw "2026-12-18"; anything that isn't a valid day
// is shown as it is.

import Foundation
import Testing
@testable import Shpindle

@Suite("ReadingStatusDate.display (task 0235)")
struct ReadingStatusDateDisplayTests {
    private let us = Locale(identifier: "en_US")
    private let utc = TimeZone(identifier: "UTC")!

    @Test func formatsAValidDayWithAMediumStyle() {
        #expect(ReadingStatusDate.display("2026-12-18", locale: us, timeZone: utc) == "Dec 18, 2026")
    }

    @Test func sameDayInAnotherTimeZone() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        #expect(ReadingStatusDate.display("2026-01-01", locale: us, timeZone: tokyo) == "Jan 1, 2026")
    }

    @Test(arguments: ["", "yesterday", "2026-13-40", "2026-02-30", "26-1-1"])
    func fallsBackToTheRawString(_ raw: String) {
        #expect(ReadingStatusDate.display(raw, locale: us, timeZone: utc) == raw)
    }
}
