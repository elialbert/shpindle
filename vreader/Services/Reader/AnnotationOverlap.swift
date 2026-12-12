// Purpose: Task 0164 — which annotations share a spot on the page. A tap on text
// covered by more than one highlight (yours and/or teammates', any number) must
// list every one of them. Pure values: the EPUB and PDF hosts feed in what they
// know and get back the ordered list of annotations to show.
//
// Overlap is by quoted text (`TeammateQuoteText`, the same rule that decides
// which teammate highlight segments are passive), so it holds for any reflow.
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
    /// Most annotations one popover lists. Bounds the work and the UI.
    static let maxListed = 50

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
        return order(hits).prefix(maxListed).map(\.ref)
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
