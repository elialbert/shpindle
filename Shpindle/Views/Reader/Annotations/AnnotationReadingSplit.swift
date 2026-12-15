// Purpose: Task 0223 — splits the Annotations list into what you have read and what is
// ahead of you, so the sheet can mark "You are here" and hide spoilers.
//
// Pure: the reader's current place and a row's place in, a verdict out.
// - No current place (nothing read yet, or the locator is not usable): everything counts
//   as read and the sheet shows no marker.
// - PDF rows compare by page; the page you are on is read.
// - EPUB rows compare by spine position then place in the chapter, the same order
//   `MergedAnnotationList` uses. A row on your page counts as read: the reader's viewport
//   gives the chapter fraction on screen, and a same-chapter row up to its end is read.
//   Without that range only the page start counts, so the next page is never shown
//   early. Another chapter is decided by spine order alone. A row with no place in its
//   chapter falls back to the book-wide place.
// - A row whose place cannot be compared (chapter not in the spine, no progress) is
//   read: hiding it would only hide something the list cannot place anyway.
//
// @coordinates-with: HighlightsSheet.swift, HighlightsSheet+Ahead.swift,
//   MergedAnnotationList.swift

import Foundation

/// Where a row sits in the book, in whatever terms its record has.
struct AnnotationSpot: Equatable, Sendable {
    let href: String?
    let page: Int?
    let progression: Double?
    let totalProgression: Double?

    init(href: String?, page: Int?, progression: Double?, totalProgression: Double?) {
        self.href = href
        self.page = page
        self.progression = progression
        self.totalProgression = totalProgression
    }

    init(_ locator: Locator) {
        self.init(href: locator.href, page: locator.page,
                  progression: locator.progression, totalProgression: locator.totalProgression)
    }

    init(_ row: MergedListRow) {
        switch row {
        case .own(.highlight(let record)): self.init(record.locator)
        case .own(.standalone(let record)): self.init(record.locator)
        case .teammate(let display):
            let a = display.annotation
            self.init(href: a.href, page: a.page, progression: a.progression,
                      totalProgression: a.totalProgression)
        }
    }
}

struct AnnotationReadingSplit: Sendable {
    /// How far past the current place a same-chapter row sits when the visible range is
    /// unknown: none, so a row after the page start is ahead (the spoiler-safe side).
    private static let epsilon = 1e-6

    private let current: AnnotationSpot?
    /// The chapter fraction on screen now (this chapter), from the reader's viewport.
    private let visible: ClosedRange<Double>?
    private let spine: MergedAnnotationList.SpineIndex

    init(current: Locator?, visible: ClosedRange<Double>? = nil, spineHrefs: [String]) {
        self.current = current.map(AnnotationSpot.init)
        self.visible = visible.flatMap {
            $0.lowerBound.isFinite && $0.upperBound.isFinite ? $0 : nil
        }
        self.spine = MergedAnnotationList.SpineIndex(spineHrefs)
    }

    /// True when the sheet should draw the "You are here" marker.
    var hasPosition: Bool {
        guard let current else { return false }
        return current.page != nil || current.href != nil || current.totalProgression != nil
    }

    func isAhead(_ spot: AnnotationSpot) -> Bool {
        guard let current, hasPosition else { return false }
        if let page = spot.page, let here = current.page { return page > here }
        // Different chapters: the spine order decides, never the page slack, so a row at the
        // start of the next chapter is ahead even when you are at the end of this one.
        if let a = chapterIndex(spot), let b = chapterIndex(current) {
            if a != b { return a > b }
            // Same chapter: compare the place in it, if both sides have one.
            if let x = localProgression(spot), let y = localProgression(current) {
                // Read through the end of the visible page; with no range, only the
                // page start counts (never guess how far the page reaches).
                // The viewport's upper bound is where the NEXT page starts, and a row on
                // that page carries exactly that value, so it is exclusive unless it is
                // the end of the chapter.
                guard let end = visible?.upperBound, end > y + Self.epsilon else {
                    return x > y + Self.epsilon
                }
                return end >= 1 - Self.epsilon ? x > end + Self.epsilon : x >= end - Self.epsilon
            }
        }
        // Chapters unresolved, or no place in the chapter on one side: the book-wide place.
        if let a = finite(spot.totalProgression), let b = finite(current.totalProgression) {
            return a > b + 1e-6
        }
        return false
    }

    private func chapterIndex(_ spot: AnnotationSpot) -> Int? {
        spot.page == nil ? spine.index(of: spot.href) : nil
    }

    private func localProgression(_ spot: AnnotationSpot) -> Double? {
        finite(spot.progression).map { min(max($0, 0), 1) }
    }

    private func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// Stable split: both halves keep the input order.
    func split<T>(_ items: [T], spot: (T) -> AnnotationSpot) -> (read: [T], ahead: [T]) {
        var read: [T] = [], ahead: [T] = []
        for item in items {
            if isAhead(spot(item)) { ahead.append(item) } else { read.append(item) }
        }
        return (read, ahead)
    }
}
