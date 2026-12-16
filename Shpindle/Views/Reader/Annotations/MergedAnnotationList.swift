// Purpose: Task 0164 — the Highlights/Notes list with teammates' annotations
// merged in. Pure builder: yours and theirs in, ordered rows and chip counts out.
//
// Rules:
// - With no teammate rows (presence off, solo, none in this book) the list is
//   exactly what `AnnotationStreamBuilder` gives: newest first.
// - With teammate rows, everything is in reading order, so a teammate note sits
//   next to the passage it is about. EPUB reading order is the publication's
//   spine plus the place in the chapter (task 0166), never a guess from book
//   progress or a file name.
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

    /// `spineHrefs` is the publication's reading order (any href form). With it,
    /// EPUB rows order by spine position then place in the chapter; without it
    /// (PDF, or before the book's spine is known) by book progress.
    static func rows(
        highlights: [HighlightRecord],
        annotations: [AnnotationRecord],
        teammates: [TeammateAnnotationDisplay],
        filter: HighlightsSheetFilter,
        person: TeamListPerson,
        presenceEnabled: Bool,
        spineHrefs: [String] = []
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
        guard !theirRows.isEmpty else { return groupingReplies(ownRows.map(MergedListRow.own)) }
        let merged = ownRows.map(MergedListRow.own) + theirRows.map(MergedListRow.teammate)
        let spine = SpineIndex(spineHrefs)
        let anchors = calibration(merged, spine: spine)
        let keyed = merged.map { (row: $0, key: sortKey($0, spine: spine, anchors: anchors)) }
        return groupingReplies(keyed.sorted { $0.key < $1.key }.map(\.row))
    }

    // MARK: - Replies (task 0227)

    /// The root a row answers, or nil for a row that is not a reply.
    private static func replyTo(_ row: MergedListRow) -> AnnotationReplyTo? {
        switch row {
        case .own(.highlight(let record)): return record.replyTo
        case .own(.standalone): return nil
        case .teammate(let display): return display.annotation.replyTo
        }
    }

    /// Whether `row` is the annotation `target` names. A teammate's row must match
    /// the author too; yours match by id (your user id is not known here, and ids
    /// are UUIDs).
    private static func row(_ row: MergedListRow, is target: AnnotationReplyTo) -> Bool {
        switch row {
        case .own(.highlight(let record)): return record.highlightId.uuidString.lowercased() == target.annotationId
        case .own(.standalone(let record)): return record.annotationId.uuidString.lowercased() == target.annotationId
        case .teammate(let display):
            return display.annotation.id.lowercased() == target.annotationId
                && display.annotation.userId.lowercased() == target.userId
        }
    }

    /// Moves each reply right under its root when the root is listed, replies in
    /// created order. A reply whose root is not listed stays where it sorted.
    static func groupingReplies(_ rows: [MergedListRow]) -> [MergedListRow] {
        guard rows.contains(where: { replyTo($0) != nil }) else { return rows }
        func rootIndex(_ index: Int) -> Int? {
            var current = index
            for _ in 0..<AnnotationThreads.maxHops {
                guard let target = replyTo(rows[current]),
                      let parent = rows.firstIndex(where: { row($0, is: target) }), parent != index else { break }
                current = parent
            }
            return current == index ? nil : current
        }
        var children: [Int: [Int]] = [:]
        var moved = Set<Int>()
        for index in rows.indices {
            if let root = rootIndex(index) {
                children[root, default: []].append(index)
                moved.insert(index)
            }
        }
        func created(_ row: MergedListRow) -> Date {
            switch row {
            case .own(.highlight(let record)): return record.createdAt
            case .own(.standalone(let record)): return record.createdAt
            case .teammate(let display): return display.annotation.createdAt ?? .distantFuture
            }
        }
        var result: [MergedListRow] = []
        for index in rows.indices where !moved.contains(index) {
            result.append(rows[index])
            let replies = (children[index] ?? []).sorted { created(rows[$0]) < created(rows[$1]) }
            result += replies.map { rows[$0] }
        }
        return result
    }

    /// "↳ reply to Sara · <meta>" for a reply; the meta label alone otherwise.
    static func withReplyLabel(
        _ meta: String, replyTo: AnnotationReplyTo?, own: [HighlightRecord], teammates: [TeammateAnnotationDisplay]
    ) -> String {
        guard let replyTo else { return meta }
        let label: String
        if own.contains(where: { $0.highlightId.uuidString.lowercased() == replyTo.annotationId }) {
            label = "\u{21B3} reply to your highlight"
        } else if let name = teammates.first(where: { $0.member.id.lowercased() == replyTo.userId })?.member.username {
            label = "\u{21B3} reply to \(name)"
        } else {
            label = "\u{21B3} reply to a teammate"
        }
        return meta.isEmpty ? label : "\(label) \u{00B7} \(meta)"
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
            // Order does not change a count, so no spine is needed here.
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

    /// The reading order, looked up from any href form: yours are stored
    /// OPF-relative (legacy engine), teammates' container-relative, either may be
    /// percent-encoded or carry a fragment. A fuzzy match must be unique.
    struct SpineIndex {
        let count: Int
        private let hrefs: [String]
        private let exact: [String: Int]

        init(_ spineHrefs: [String]) {
            hrefs = spineHrefs.map(Self.plain)
            count = hrefs.count
            exact = Dictionary(hrefs.enumerated().map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        }

        func index(of href: String?) -> Int? {
            guard let href, count > 0 else { return nil }
            let stored = Self.plain(href)
            guard !stored.isEmpty else { return nil }
            if let hit = exact[stored] { return hit }
            let nested = hrefs.indices.filter {
                hrefs[$0].hasSuffix("/" + stored) || stored.hasSuffix("/" + hrefs[$0])
            }
            if nested.count == 1 { return nested[0] }
            if nested.count > 1 { return nil }
            let base = (stored as NSString).lastPathComponent
            let named = hrefs.indices.filter { (hrefs[$0] as NSString).lastPathComponent == base }
            return named.count == 1 ? named[0] : nil
        }

        private static func plain(_ href: String) -> String {
            let path = String(href.prefix { $0 != "#" })
            let decoded = path.removingPercentEncoding ?? path
            return decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        }
    }

    /// A row with both book progress and a place in its chapter.
    private struct Anchor {
        let total: Double
        let local: Double
    }

    /// What the rows say about where each chapter sits in the book.
    private struct Calibration {
        var anchors: [Int: [Anchor]] = [:]
        /// Book progress of every row in a known chapter, by chapter.
        var totals: [(chapter: Int, total: Double)] = []
    }

    private static func calibration(_ rows: [MergedListRow], spine: SpineIndex) -> Calibration {
        var result = Calibration()
        for row in rows {
            let spot = spot(row)
            guard spot.page == nil, let index = spine.index(of: spot.href),
                  let total = spot.total, total.isFinite else { continue }
            let t = min(max(total, 0), 1)
            result.totals.append((index, t))
            if let local = spot.progression, local.isFinite {
                result.anchors[index, default: []].append(Anchor(total: t, local: min(max(local, 0), 1)))
            }
        }
        result.anchors = result.anchors.mapValues { $0.sorted { $0.total < $1.total } }
        return result
    }

    /// Where in its chapter a row with only book progress sits, on the chapter's own
    /// scale (not the book's): the chapter's rows that have both positions give its
    /// slope (outermost two, so it extrapolates on the same line). With one such row
    /// the chapter's length is the longest that keeps its start after the previous
    /// chapters' rows and its end before the next chapters'. Nil with none to go by.
    private static func estimatedPlace(
        total: Double, chapter: Int, calibration: Calibration
    ) -> Double? {
        let anchors = calibration.anchors[chapter] ?? []
        guard let first = anchors.first, let last = anchors.last else { return nil }
        let t = min(max(total, 0), 1)
        var slope: Double? = nil
        if last.total - first.total > 1e-9, last.local > first.local {
            // Interpolate inside, extrapolate with the outer slope outside.
            if t > first.total, t < last.total,
               let lo = anchors.last(where: { $0.total <= t }),
               let hi = anchors.first(where: { $0.total > t }), hi.total > lo.total {
                return lo.local + (hi.local - lo.local) * (t - lo.total) / (hi.total - lo.total)
            }
            slope = (last.local - first.local) / (last.total - first.total)
        } else {
            let before = calibration.totals.filter { $0.chapter < chapter }.map(\.total).max() ?? 0
            let after = calibration.totals.filter { $0.chapter > chapter }.map(\.total).min() ?? 1
            var length = Double.greatestFiniteMagnitude
            if first.local > 0 { length = min(length, (first.total - before) / first.local) }
            if first.local < 1 { length = min(length, (after - first.total) / (1 - first.local)) }
            if length > 1e-9, length < .greatestFiniteMagnitude { slope = 1 / length }
        }
        guard let slope else { return first.local }
        let anchor = t >= last.total ? last : first
        return min(max(anchor.local + (t - anchor.total) * slope, 0), 1)
    }

    /// PDF rows order by page. EPUB rows by spine position plus place in the
    /// chapter; a row without a place in the chapter by its book progress, kept
    /// inside its chapter; a row whose chapter is not in the spine by its book
    /// progress scaled onto the spine; with no spine, by book progress. Unknown
    /// sorts last.
    private static func sortKey(
        _ row: MergedListRow, spine: SpineIndex, anchors: Calibration
    ) -> SortKey {
        let spot = spot(row)
        let local = (spot.progression?.isFinite == true) ? spot.progression.map { min(max($0, 0), 1) } : nil
        let within = local ?? 0
        if let page = spot.page { return SortKey(primary: Double(page), secondary: within, id: row.id) }
        let total = (spot.total?.isFinite == true) ? spot.total.map { min(max($0, 0), 1) } : nil
        let scale = spine.count > 0 ? Double(spine.count) : 1
        // Just under the next chapter, so the end of one never passes the next.
        let below = 0.999_999
        if let index = spine.index(of: spot.href) {
            let start = Double(index)
            if let local { return SortKey(primary: start + min(local, below), secondary: total ?? local, id: row.id) }
            if let total {
                // Same scale as rows with a place in the chapter: read the place off
                // the chapter's own rows that have both, not off total * spine.count.
                if let estimate = estimatedPlace(total: total, chapter: index, calibration: anchors) {
                    return SortKey(primary: start + min(estimate, below), secondary: total, id: row.id)
                }
                return SortKey(primary: min(max(total * scale, start), start + below), secondary: total, id: row.id)
            }
            return SortKey(primary: start, secondary: 0, id: row.id)
        }
        if let total {
            return SortKey(primary: min(total * scale, scale - 1 + below), secondary: within, id: row.id)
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
