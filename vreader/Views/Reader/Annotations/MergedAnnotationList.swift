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
        return merged.sorted { lhs, rhs in
            let l = sortKey(lhs), r = sortKey(rhs)
            return l < r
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

    private static func sortKey(_ row: MergedListRow) -> SortKey {
        switch row {
        case .own(let item):
            let locator: Locator
            switch item {
            case .highlight(let record): locator = record.locator
            case .standalone(let record): locator = record.locator
            }
            return key(page: locator.page, total: locator.totalProgression,
                       progression: locator.progression, id: row.id)
        case .teammate(let display):
            let a = display.annotation
            return key(page: a.page, total: a.totalProgression, progression: a.progression, id: row.id)
        }
    }

    /// PDF rows order by page; EPUB rows by book progress. Unknown sorts last.
    private static func key(page: Int?, total: Double?, progression: Double?, id: String) -> SortKey {
        let within = (progression?.isFinite == true) ? (progression ?? 0) : 0
        if let page { return SortKey(primary: Double(page), secondary: within, id: id) }
        if let total, total.isFinite { return SortKey(primary: total, secondary: within, id: id) }
        return SortKey(primary: .greatestFiniteMagnitude, secondary: within, id: id)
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
