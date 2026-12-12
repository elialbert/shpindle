// Purpose: Task 0164 — which annotations share a spot on the page. A tap on text
// covered by more than one highlight (yours and/or teammates', any number) must
// list every one of them. Pure values: the EPUB and PDF hosts feed in what they
// know and get back the ordered list of annotations to show.
//
// PDF and the EPUB page hit-test the tap point against what is drawn (task 0166:
// `refs(hit:tapped:in:)`). Quote-text overlap (`refs(tapped:in:)`, the rule that
// decides which teammate segments are passive) is only the EPUB fallback when the
// page cannot be asked.
//
// @coordinates-with: ReadiumDecorationHighlightAdapter+Teammates.swift,
//   AnnotationOverlapSheet.swift, PDFViewBridge.swift

import Foundation

/// One annotation at a spot: yours (by record id) or a teammate's (by wire id).
enum AnnotationRef: Hashable, Sendable {
    case own(UUID)
    case teammate(String)
}

/// What the resolver needs to know about one annotation.
struct OverlapCandidate: Sendable, Equatable {
    let ref: AnnotationRef
    /// Compared after mapping to the same form by the caller (EPUB: spine href;
    /// PDF: "page-N"). Nil only matches nil.
    let location: String?
    let quote: String
    /// Reading position (0...1) used to order teammates; nil sorts last.
    let position: Double?
}

enum AnnotationOverlap {
    /// The tapped annotation plus every other one in the same place whose quote
    /// overlaps it. Yours first, then teammates by position then id. A lone
    /// annotation comes back as a single ref, which callers treat as "no overlap".
    static func refs(tapped: AnnotationRef, in candidates: [OverlapCandidate]) -> [AnnotationRef] {
        guard let anchor = candidates.first(where: { $0.ref == tapped }) else { return [tapped] }
        let anchorText = TeammateQuoteText(anchor.quote)
        var hits: [OverlapCandidate] = [anchor]
        for other in candidates where other.ref != tapped && other.location == anchor.location {
            if !anchorText.overlaps(with: [TeammateQuoteText(other.quote)]).isEmpty
                || !TeammateQuoteText(other.quote).overlaps(with: [anchorText]).isEmpty {
                hits.append(other)
            }
        }
        return order(hits).map(\.ref)
    }

    /// Task 0166: the annotations whose rendered text is under the tap (`hit`, from
    /// the page's own layout), plus the tapped one, ordered for the popover. Refs
    /// that are not candidates (a decoration from elsewhere) are dropped; an unknown
    /// tapped ref comes back alone.
    static func refs(hit: [AnnotationRef], tapped: AnnotationRef, in candidates: [OverlapCandidate]) -> [AnnotationRef] {
        var wanted = Set(hit)
        wanted.insert(tapped)
        var seen = Set<AnnotationRef>()
        let found = candidates.filter { wanted.contains($0.ref) && seen.insert($0.ref).inserted }
        guard found.contains(where: { $0.ref == tapped }) else { return [tapped] }
        return order(found).map(\.ref)
    }

    /// Yours first (by position), then teammates by position, ties by id.
    static func order(_ items: [OverlapCandidate]) -> [OverlapCandidate] {
        func key(_ item: OverlapCandidate) -> (Int, Double, String) {
            switch item.ref {
            case .own(let id): return (0, item.position ?? 2, id.uuidString)
            case .teammate(let id): return (1, item.position ?? 2, id)
            }
        }
        return items.sorted { key($0) < key($1) }
    }
}

// MARK: - What the popover lists

/// One line of the overlap popover: who, what text, what note.
struct AnnotationOverlapEntry: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case own(UUID)
        case teammate(String)
    }
    let source: Source
    let quote: String
    let note: String?
    /// "You", or the teammate's name.
    let authorLabel: String
    /// The teammate's badge letter and colour; nil for yours.
    let initial: String?
    let colorSlot: Int?

    var id: String {
        switch source {
        case .own(let id): return "own:\(id.uuidString)"
        case .teammate(let id): return "team:\(id)"
        }
    }

    var isOwn: Bool { if case .own = source { return true } else { return false } }
}

/// Posted by a reader bridge when a tap lands on more than one annotation.
/// `object` is an `AnnotationOverlapEvent`.
struct AnnotationOverlapEvent: Sendable, Equatable {
    let entries: [AnnotationOverlapEntry]
    let sourceRect: CGRect
}

extension Notification.Name {
    static let annotationOverlapTapped = Notification.Name("shpindle.annotationOverlapTapped")
}

extension AnnotationOverlap {
    static func candidate(own record: HighlightRecord, location: String?) -> OverlapCandidate {
        OverlapCandidate(
            ref: .own(record.highlightId), location: location, quote: record.selectedText,
            position: position(page: record.locator.page, total: record.locator.totalProgression,
                               progression: record.locator.progression))
    }

    static func candidate(teammate display: TeammateAnnotationDisplay, location: String?) -> OverlapCandidate {
        let a = display.annotation
        return OverlapCandidate(
            ref: .teammate(a.id), location: location, quote: a.quote,
            position: position(page: a.page, total: a.totalProgression, progression: a.progression))
    }

    /// One comparable number per annotation; PDF by page, EPUB by book progress.
    private static func position(page: Int?, total: Double?, progression: Double?) -> Double? {
        if let page { return Double(page) + (progression ?? 0) }
        if let total, total.isFinite { return total }
        return nil
    }

    /// The popover entries for `refs`. A ref that no longer resolves is skipped.
    static func entries(
        for refs: [AnnotationRef],
        own: [HighlightRecord],
        teammates: [TeammateAnnotationDisplay]
    ) -> [AnnotationOverlapEntry] {
        refs.compactMap { ref in
            switch ref {
            case .own(let id):
                guard let record = own.first(where: { $0.highlightId == id }) else { return nil }
                return AnnotationOverlapEntry(
                    source: .own(id), quote: record.selectedText,
                    note: record.note?.isEmpty == false ? record.note : nil,
                    authorLabel: "You", initial: nil, colorSlot: nil)
            case .teammate(let id):
                guard let display = teammates.first(where: { $0.annotation.id == id }) else { return nil }
                let content = TeammateAnnotationCardContent(display)
                return AnnotationOverlapEntry(
                    source: .teammate(id), quote: display.annotation.quote,
                    note: display.annotation.note?.isEmpty == false ? display.annotation.note : nil,
                    authorLabel: content.authorLabel, initial: content.initial,
                    colorSlot: content.colorSlot)
            }
        }
    }

    /// Posts the popover event when more than one annotation shares the tap;
    /// returns false when the tap is for a single annotation (today's direct path).
    /// `hit` is what the page found under the tap; nil falls back to quote overlap.
    @MainActor
    @discardableResult
    static func postIfOverlapping(
        tapped: AnnotationRef,
        hit: [AnnotationRef]? = nil,
        candidates: [OverlapCandidate],
        own: [HighlightRecord],
        teammates: [TeammateAnnotationDisplay],
        rect: CGRect
    ) -> Bool {
        let refs = hit.map { refs(hit: $0, tapped: tapped, in: candidates) } ?? refs(tapped: tapped, in: candidates)
        let listed = entries(for: refs, own: own, teammates: teammates)
        guard listed.count > 1 else { return false }
        NotificationCenter.default.post(
            name: .annotationOverlapTapped,
            object: AnnotationOverlapEvent(entries: listed, sourceRect: rect))
        return true
    }
}
