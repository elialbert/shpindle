// Purpose: Task 0245 — what makes teammate notes one update-center row: one teammate, one
// book, one writing session (each note within `gap` of the one before it, by the note's own
// created time, never by when this phone fetched it), and the header text that says so.
//
// Pure values: no SwiftData, no clock, so the grouping and the wording are unit-tested.
//
// @coordinates-with: PersistenceActor+UpdateCenter.swift, TeamUpdateNoteStore.swift,
//   UpdateCenterView.swift

import Foundation

enum TeamNoteSessions {
    /// A pause longer than this ends a session (owner may flip: 45 min).
    static let gap: TimeInterval = 45 * 60

    /// Splits items (any order) into runs where each item is within `gap` of the previous one.
    /// Runs come out oldest first, each run oldest first.
    static func split<T>(_ items: [T], date: (T) -> Date) -> [[T]] {
        let sorted = items.sorted { date($0) < date($1) }
        var runs: [[T]] = []
        for item in sorted {
            if let last = runs.last?.last, date(item).timeIntervalSince(date(last)) <= gap {
                runs[runs.count - 1].append(item)
            } else {
                runs.append([item])
            }
        }
        return runs
    }

    /// Whether a new run continues an existing session: the two spans are within `gap` of each other.
    static func continues(existing: TeamSessionSpan, first: Date, last: Date, userId: String) -> Bool {
        existing.userId == userId
            && first <= existing.last.addingTimeInterval(gap)
            && last >= existing.first.addingTimeInterval(-gap)
    }
}

/// What a teammate row's header needs, read from the side store.
struct TeamSessionSummary: Sendable, Equatable {
    let userName: String?
    let count: Int
    let noteCount: Int
    let highlightCount: Int
    let first: Date
    let last: Date
}

enum TeamSessionHeader {
    /// "Sara · 6 notes in The Witch".
    static func title(_ summary: TeamSessionSummary, book: String) -> String {
        let who = summary.userName ?? "A teammate"
        return "\(who) · \(what(summary)) in \(book)"
    }

    private static func what(_ s: TeamSessionSummary) -> String {
        let count = max(s.count, 1)
        // The cache may have lost some notes: name the kind only when it is known for all.
        let known = s.noteCount + s.highlightCount == count
        if known, s.highlightCount == 0 { return count == 1 ? "1 note" : "\(count) notes" }
        if known, s.noteCount == 0 { return count == 1 ? "1 highlight" : "\(count) highlights" }
        return count == 1 ? "1 note or highlight" : "\(count) notes and highlights"
    }

    /// "Ch. 12–13 · Sat 3:10–3:52 PM": chapter range (when known) and the session's span.
    static func subtitle(
        _ summary: TeamSessionSummary, chapters: String?, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let when = timeSpan(first: summary.first, last: summary.last, calendar: calendar, locale: locale)
        guard let chapters, !chapters.isEmpty else { return when }
        return "\(chapters) · \(when)"
    }

    /// One chapter title, or "First – Last" in reading order for several.
    static func chapterRange(_ titles: [String]) -> String? {
        var distinct: [String] = []
        for title in titles where !title.isEmpty && !distinct.contains(title) { distinct.append(title) }
        switch distinct.count {
        case 0: return nil
        case 1: return distinct[0]
        default: return "\(distinct[0]) – \(distinct[distinct.count - 1])"
        }
    }

    /// "Sat 3:10–3:52 PM", "Sat 3:10 PM", across midnight "Sat 11:50 PM – Sun 12:20 AM".
    static func timeSpan(first: Date, last: Date, calendar: Calendar, locale: Locale) -> String {
        let dayFormat = DateFormatter()
        dayFormat.calendar = calendar
        dayFormat.locale = locale
        dayFormat.timeZone = calendar.timeZone
        dayFormat.setLocalizedDateFormatFromTemplate("EEE")
        let timeFormat = DateFormatter()
        timeFormat.calendar = calendar
        timeFormat.locale = locale
        timeFormat.timeZone = calendar.timeZone
        timeFormat.timeStyle = .short
        timeFormat.dateStyle = .none
        let day = dayFormat.string(from: first)
        // Newer OSes put a narrow no-break space before AM/PM; the header reads with a plain one.
        func plain(_ s: String) -> String {
            s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let start = plain(timeFormat.string(from: first))
        let end = plain(timeFormat.string(from: last))
        if !calendar.isDate(first, inSameDayAs: last) {
            return "\(day) \(start) – \(dayFormat.string(from: last)) \(end)"
        }
        if start == end { return "\(day) \(start)" }
        // "3:10 PM" and "3:52 PM" share the suffix: "3:10–3:52 PM".
        let suffix = String(end.drop { $0.isNumber || $0 == ":" || $0 == "." })
        if !suffix.isEmpty, start.hasSuffix(suffix) {
            return "\(day) \(start.dropLast(suffix.count))–\(end)"
        }
        return "\(day) \(start)–\(end)"
    }
}
