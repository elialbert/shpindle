// Purpose: Task 0180 — reading status on a book (shpindex §24.3): the four
// statuses, local calendar dates, and the merged view the UI shows.
//
// @coordinates-with: ReadingStatsStore.swift, ReadingStatusPicker.swift

import Foundation

/// §24.3 `status`. `nil` (no status) is a separate state.
enum ReadingStatus: String, Codable, Sendable, CaseIterable, Identifiable {
    case want, reading, finished, dnf

    var id: String { rawValue }

    var label: String {
        switch self {
        case .want: "Want to read"
        case .reading: "Reading"
        case .finished: "Finished"
        case .dnf: "Did not finish"
        }
    }
}

/// What the book details screen shows: the server state with local edits on top.
struct ReadingStatusInfo: Sendable, Equatable {
    var status: ReadingStatus?
    /// `YYYY-MM-DD`, the user's local date.
    var startedAt: String?
    var finishedAt: String?
}

/// §24.3 dates: a Gregorian `YYYY-MM-DD` for the user's local day, never a time zone.
enum ReadingStatusDate {
    /// The user's local day, always on the Gregorian calendar (a Buddhist or
    /// Islamic device calendar would give another year and day).
    static func string(from date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// A `YYYY-MM-DD` day in the reader's locale, medium style ("Dec 18, 2026").
    /// The raw string when it isn't a valid day. The day is built on the Gregorian
    /// calendar in `timeZone` and shown in the same zone, so it never shifts.
    static func display(
        _ value: String, locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String {
        guard isValid(value) else { return value }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return value }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return value }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// True for a well-formed `YYYY-MM-DD` from 1900 on.
    static func isValid(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard value.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year >= 1900, (1...12).contains(month), (1...31).contains(day) else { return false }
        var components = DateComponents(year: year, month: month, day: day)
        components.calendar = Calendar(identifier: .gregorian)
        return components.isValidDate
    }
}
