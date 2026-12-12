// Purpose: Task 0164 — the Highlights/Notes list with teammates' annotations
// merged in. Pure builder: yours and theirs in, ordered rows and chip counts out.
//
// Rules:
// - With no teammate rows (presence off, solo, none in this book) the list is
//   exactly what `AnnotationStreamBuilder` gives: newest first.
// - With teammate rows, everything is in reading order, so a teammate note sits
//   next to the passage it is about.
// - People filter: All / Mine / one teammate. Mine hides teammate rows; a
//   teammate hides yours.
// - Teammate rows are read-only values; nothing here touches the store.
//
// @coordinates-with: AnnotationStreamBuilder.swift, HighlightsSheet.swift,
//   TeamAnnotations.swift

import Foundation

/// Whose annotations the list shows.
enum TeamListPerson: Hashable, Sendable {
    case all
    case mine
    case teammate(String)
}

/// One row of the merged list.
enum MergedListRow: Identifiable, Equatable, Sendable {
    case own(AnnotationStreamItem)
    case teammate(TeammateAnnotationDisplay)

    var id: String {
        switch self {
        case .own(let item): return item.id.uuidString
        case .teammate(let display): return display.decorationId
        }
    }
}

enum MergedAnnotationList {

    /// Teammates who have rows to show, in a stable order (first appearance).
    static func people(in teammates: [TeammateAnnotationDisplay]) -> [TeamMember] {
        var seen = Set<String>()
        return teammates.compactMap { display in
            seen.insert(display.member.id).inserted ? display.member : nil
        }
    }

    /// A selection whose teammate is gone (presence turned off, they left) falls
    /// back to All instead of showing an empty list nobody can explain.
    static func resolved(_ person: TeamListPerson, teammates: [TeammateAnnotationDisplay]) -> TeamListPerson {
        guard case .teammate(let id) = person else { return person }
        return teammates.contains { $0.member.id == id } ? person : .all
    }

    static func rows(
        highlights: [HighlightRecord],
        annotations: [AnnotationRecord],
        teammates: [TeammateAnnotationDisplay],
        filter: HighlightsSheetFilter,
        person: TeamListPerson,
        presenceEnabled: Bool
    ) -> [MergedListRow] {
        let shownTeammates = presenceEnabled ? teammates : []
        let person = resolved(person, teammates: shownTeammates)
        let ownRows: [AnnotationStreamItem]
        if case .teammate = person {
            ownRows = []
        } else {
            ownRows = AnnotationStreamBuilder.stream(
                highlights: highlights, annotations: annotations, filter: filter)
        }
        let theirRows: [TeammateAnnotationDisplay]
        if person == .mine {
            theirRows = []
        } else {
            theirRows = shownTeammates.filter { display in
                if case .teammate(let id) = person, display.member.id != id { return false }
                return passes(display, filter: filter)
            }
        }
        guard !theirRows.isEmpty else { return ownRows.map(MergedListRow.own) }
        let merged = ownRows.map(MergedListRow.own) + theirRows.map(MergedListRow.teammate)
        let starts = chapterStarts(merged)
        return merged.sorted { lhs, rhs in
            sortKey(lhs, starts: starts) < sortKey(rhs, starts: starts)
        }
    }

    /// Chip counts for the rows the current person filter would show.
    static func counts(
        highlights: [HighlightRecord],
        annotations: [AnnotationRecord],
        teammates: [TeammateAnnotationDisplay],
        person: TeamListPerson,
        presenceEnabled: Bool
    ) -> [HighlightsSheetFilter: Int] {
        var result: [HighlightsSheetFilter: Int] = [:]
        for filter in [HighlightsSheetFilter.all, .highlights, .notes, .bookmarks] {
            result[filter] = rows(
                highlights: highlights, annotations: annotations, teammates: teammates,
                filter: filter, person: person, presenceEnabled: presenceEnabled).count
        }
        return result
    }

    static func passes(_ display: TeammateAnnotationDisplay, filter: HighlightsSheetFilter) -> Bool {
        switch filter {
        case .all: return true
        case .highlights: return display.annotation.kind == .highlight
        case .notes: return display.annotation.kind == .note || display.annotation.note?.isEmpty == false
        case .bookmarks: return false
        }
    }

    // MARK: - Reading order

    private struct SortKey: Comparable {
        let primary: Double
        let secondary: Double
        let id: String
        static func < (a: SortKey, b: SortKey) -> Bool {
            if a.primary != b.primary { return a.primary < b.primary }
            if a.secondary != b.secondary { return a.secondary < b.secondary }
            return a.id < b.id
        }
    }

    /// The spot a row is ordered by: its href, page and progressions.
    private struct Spot {
        let href: String?
        let page: Int?
        let total: Double?
        let progression: Double?
    }

    private static func spot(_ row: MergedListRow) -> Spot {
        switch row {
        case .own(let item):
            let locator: Locator
            switch item {
            case .highlight(let record): locator = record.locator
            case .standalone(let record): locator = record.locator
            }
            return Spot(href: locator.href, page: locator.page,
                        total: locator.totalProgression, progression: locator.progression)
        case .teammate(let display):
            let a = display.annotation
            return Spot(href: a.href, page: a.page, total: a.totalProgression, progression: a.progression)
        }
    }

    /// Hrefs are compared by file name: yours are spine-relative, teammates' container-relative.
    private static func hrefKey(_ href: String?) -> String? {
        href.flatMap { $0.split(separator: "/").last.map(String.init) }
    }

    /// Where each chapter starts in the book (the smallest book progress seen in it),
    /// learnt from rows that have both. A row without book progress is placed at its
    /// chapter's start plus its place in the chapter, so it lands among the right neighbours
    /// instead of after everything.
    private static func chapterStarts(_ rows: [MergedListRow]) -> [String: Double] {
        var starts: [String: Double] = [:]
        for row in rows {
            let spot = spot(row)
            guard spot.page == nil, let key = hrefKey(spot.href), let total = spot.total, total.isFinite else { continue }
            let start = max(0, total - ((spot.progression?.isFinite == true) ? (spot.progression ?? 0) : 0) * 0.05)
            starts[key] = min(starts[key] ?? start, start)
        }
        return starts
    }

    /// PDF rows order by page; EPUB rows by book progress, else chapter start. Unknown sorts last.
    private static func sortKey(_ row: MergedListRow, starts: [String: Double]) -> SortKey {
        let spot = spot(row)
        let within = (spot.progression?.isFinite == true) ? (spot.progression ?? 0) : 0
        if let page = spot.page { return SortKey(primary: Double(page), secondary: within, id: row.id) }
        if let total = spot.total, total.isFinite { return SortKey(primary: total, secondary: within, id: row.id) }
        if let key = hrefKey(spot.href), let start = starts[key] {
            return SortKey(primary: start + within * 0.05, secondary: within, id: row.id)
        }
        return SortKey(primary: .greatestFiniteMagnitude, secondary: within, id: row.id)
    }
}

// MARK: - Jump target

extension MergedAnnotationList {
    /// Where tapping a teammate row goes. Nil when the book key is not a valid
    /// fingerprint. The href stays container-relative; the reader maps it onto the
    /// reading order the same way as every other jump.
    static func jumpLocator(for display: TeammateAnnotationDisplay, bookFingerprintKey: String) -> Locator? {
        guard let fingerprint = DocumentFingerprint(canonicalKey: bookFingerprintKey) else { return nil }
        let a = display.annotation
        return Locator.validated(
            bookFingerprint: fingerprint,
            href: a.href,
            progression: a.progression,
            totalProgression: a.totalProgression,
            page: a.page,
            textQuote: a.quote.isEmpty ? nil : a.quote,
            textContextBefore: a.textBefore,
            textContextAfter: a.textAfter)
    }
}
