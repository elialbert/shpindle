// Purpose: Teammate annotation decorations for the Readium EPUB navigator (task 0099).
// Teammates' highlights paint in their own decoration group, separate from the
// user's "highlights" group, so they never touch the user's records, the
// HighlightCoordinator or the sync feed. Each annotation draws a tinted box in the
// teammate's colour plus a small initial badge.
//
// @coordinates-with: ReadiumDecorationHighlightAdapter.swift, TeamAnnotations.swift,
//   TeammateAnnotationCard.swift

#if canImport(UIKit)
import Foundation
import UIKit
import ReadiumShared
import ReadiumNavigator

/// Readium activates ONE decoration per tap, in an order we do not control (groups
/// are walked in random order per launch). So own-vs-teammate arbitration is done by
/// markup: a teammate decoration that overlaps one of the user's own highlights is
/// rendered "passive" (nothing clickable inside its bounds), so a tap there can only
/// ever reach the user's own highlight and keeps its menu. Readium falls back to
/// treating every child of a decoration as clickable when it has no
/// `data-activable` element, so a passive decoration carries one that is parked far
/// off-page.
enum ReadiumTeammateClickable {
    static func attribute(_ active: Bool) -> String { active ? " data-activable=\"1\"" : "" }
    static func parked(_ active: Bool) -> String {
        active ? "" : "<i data-activable=\"1\" style=\"position:absolute;left:-99999px;top:0;width:0;height:0\"></i>"
    }
}

/// Style for the tinted teammate highlight (replaces Readium's `.highlight`, whose
/// clickable area cannot be switched off per decoration).
enum ReadiumTeammateHighlight {
    static var styleId: Decoration.Style.Id { "teammate-highlight" }

    struct Config: Hashable { let hex: UInt32; let activable: Bool }

    static var template: HTMLDecorationTemplate {
        HTMLDecorationTemplate(
            layout: .boxes,
            element: { decoration in markup(for: decoration.style.config as? Config) },
            stylesheet: ".vr-tm-hl { border-radius: 3px; box-sizing: border-box; }")
    }

    static func markup(for config: Config?) -> String {
        let hex = String(format: "%06X", config?.hex ?? TeammateColor.fallbackHex)
        let active = config?.activable ?? false
        return "<div class=\"vr-tm-hl\"\(ReadiumTeammateClickable.attribute(active)) "
            + "style=\"background-color:#\(hex)4D !important\">\(ReadiumTeammateClickable.parked(active))</div>"
    }
}

/// Style for the initial badge decoration, with its HTML template.
enum ReadiumTeammateBadge {
    static var styleId: Decoration.Style.Id { "teammate-badge" }
    static let suffix = ":badge"

    /// `slot` moves the badge down the margin so badges of teammate highlights
    /// sharing text stack one under the other instead of on top of each other
    /// (task 0164; vertical since 0229, as the margin is only one badge wide).
    struct Config: Hashable {
        let initial: String
        let hex: UInt32
        let activable: Bool
        var slot: Int = 0
    }

    static let slotWidth = 16
    static let maxSlot = 5

    static var template: HTMLDecorationTemplate {
        HTMLDecorationTemplate(
            // Task 0229: `.page` sizes the box to the page column starting at its left edge, and
            // `.bounds` puts its top at the highlight's first line, so the badge sits in the left
            // page margin (fixed 24px; the app has no margin setting) level with the first line,
            // never over text and never above the page top.
            layout: .bounds,
            width: .page,
            element: { decoration in markup(for: decoration.style.config as? Config) },
            stylesheet: """
            .vr-tm { position: relative; pointer-events: none; }
            .vr-tm-badge { position: absolute; left: 5px; top: 2px; top: max(0px, calc(0.5lh - 7px));
                min-width: 14px; height: 14px; z-index: 2147483000;
                padding: 0 3px; box-sizing: border-box; border-radius: 7px; color: #fff;
                display: flex; align-items: center; justify-content: center;
                font: 600 9px/12px -apple-system, sans-serif; text-align: center;
                border: 1px solid rgba(255,255,255,.85); }
            """)
    }

    /// Only the badge `<span>` is clickable, never the (quote-wide) bounds box.
    static func markup(for config: Config?) -> String {
        let text = escape(config?.initial ?? "?")
        let hex = String(format: "%06X", config?.hex ?? TeammateColor.fallbackHex)
        let active = config?.activable ?? false
        let slot = min(max(config?.slot ?? 0, 0), maxSlot)
        let down = slot == 0 ? "" : "margin-top:\(slot * slotWidth)px;"
        return "<div class=\"vr-tm\"><span class=\"vr-tm-badge\"\(ReadiumTeammateClickable.attribute(active)) "
            + "style=\"\(down)background:#\(hex)\">\(text)</span>\(ReadiumTeammateClickable.parked(active))</div>"
    }

    nonisolated static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension ReadiumDecorationHighlightAdapter {
    static var teammateGroup: DecorationGroup { "teammate-highlights" }

    /// Replaces the teammate set. Empty clears every teammate decoration.
    func setTeammateAnnotations(_ items: [TeammateAnnotationDisplay], me: TeamMember? = nil) {
        guard items != teammateItems || me != teammateMe else { return }
        let ownFoldChanged = AnnotationThreads.renderPlan(own: ownRecords, teammates: items, me: me).hiddenOwn
            != threadPlan.hiddenOwn
        teammateItems = items
        teammateMe = me
        // Task 0227: a teammate root arriving or leaving folds or unfolds your replies.
        if ownFoldChanged { restore(records: ownRecords, forHref: nil, using: nil) }
        applyTeammateDecorations()
    }

    func applyTeammateDecorations() {
        guard let navigator else { return }
        // Task 0105: each own quote is normalised once per pass, not once per pair.
        let own = ownSpans.map { (href: $0.href, text: TeammateQuoteText($0.quote)) }
        // Task 0227: replies whose root is drawn are not drawn; their authors' badges
        // stack after the root's.
        let plan = threadPlan
        let drawn = teammateItems.filter { !plan.hiddenTeammates.contains($0.id) }
        let ownRoots = ownRecords.filter { plan.replyBadges[.own($0.highlightId)] != nil }
        let slots = Self.badgeSlots(
            for: ownRoots.map { (id: AnnotationThreadSource.own($0.highlightId).tapId, href: Self.spineHref(for: $0),
                                 quote: $0.selectedText, width: plan.replyBadges[.own($0.highlightId)]?.count ?? 0) }
                + drawn.map { (id: $0.id, href: $0.annotation.href, quote: $0.annotation.quote,
                               width: 1 + (plan.replyBadges[.teammate($0.id)]?.count ?? 0)) },
            spineHrefs: spineHrefs)
        var decorations = drawn.flatMap {
            Self.teammateDecorations(
                for: $0, spineHrefs: spineHrefs, own: own, badgeSlot: slots[$0.id] ?? 0,
                replyBadges: plan.replyBadges[.teammate($0.id)] ?? [])
        }
        for record in ownRoots {
            let id = AnnotationThreadSource.own(record.highlightId).tapId
            decorations += Self.ownRootReplyBadges(
                for: record, authors: plan.replyBadges[.own(record.highlightId)] ?? [],
                spineHrefs: spineHrefs, firstSlot: slots[id] ?? 0)
        }
        guard decorations != teammateSubmitted, teammateApplied || !decorations.isEmpty else { return }
        teammateSubmitted = decorations
        teammateApplied = !decorations.isEmpty
        navigator.apply(decorations: decorations, in: Self.teammateGroup)
        onDecorationsChanged?()
    }

    func observeTeammateInteractions(on navigator: any DecorableNavigator) {
        navigator.observeDecorationInteractions(inGroup: Self.teammateGroup) { [weak self] event in
            guard let id = Self.teammateAnnotationId(fromDecorationId: event.decoration.id) else { return }
            let rect = event.rect
                ?? event.point.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) } ?? .zero
            // A teammate decoration that overlaps an own highlight is passive, so this
            // only fires where the user has no highlight of their own, or on a badge.
            // Task 0164/0166: a spot shared with others lists them all.
            self?.presentTap(
                tapped: .teammate(id), decorationId: event.decoration.id, point: event.point, rect: rect
            ) {
                NotificationCenter.default.post(
                    name: .teammateAnnotationTapped,
                    object: TeammateAnnotationTapEvent(annotationId: id, sourceRect: rect))
            }
        }
    }

    /// `team:<id>`, `team:<id>:badge` or `team:<id>:part<N>` back to the annotation
    /// id. Nil for anything else.
    nonisolated static func teammateAnnotationId(fromDecorationId id: String) -> String? {
        guard id.hasPrefix(TeammateAnnotationDisplay.decorationPrefix) else { return nil }
        var rest = String(id.dropFirst(TeammateAnnotationDisplay.decorationPrefix.count))
        if rest.hasSuffix(ReadiumTeammateBadge.suffix) {
            rest.removeLast(ReadiumTeammateBadge.suffix.count)
            // Task 0227: a reply badge `…:r<N>:badge` belongs to the thread's root.
            if let marker = rest.range(of: replyBadgeInfix, options: .backwards),
               !rest[marker.upperBound...].isEmpty,
               rest[marker.upperBound...].allSatisfy({ $0.isASCII && $0.isNumber }) {
                rest = String(rest[..<marker.lowerBound])
            }
        } else if let marker = rest.range(of: partSuffix, options: .backwards),
                  !rest[marker.upperBound...].isEmpty, rest[marker.upperBound...].allSatisfy({ $0.isASCII && $0.isNumber }) {
            rest = String(rest[..<marker.lowerBound])
        }
        return rest.isEmpty ? nil : rest
    }

    nonisolated static var partSuffix: String { ":part" }
    /// Task 0227: `team:<root>:r<N>:badge` is the badge of the root's N-th reply.
    nonisolated static var replyBadgeInfix: String { ":r" }

    /// Task 0227: the badges of the replies to one of your highlights (yours have no
    /// badge of their own), from `firstSlot` on. Their id names your highlight as
    /// `own-<uuid>`, so a tap opens its thread.
    nonisolated static func ownRootReplyBadges(
        for record: HighlightRecord, authors: [AnnotationThreadAuthor], spineHrefs: [String], firstSlot: Int
    ) -> [Decoration] {
        guard let base = decoration(for: record, spineHrefs: spineHrefs) else { return [] }
        let prefix = TeammateAnnotationDisplay.decorationPrefix + AnnotationThreadSource.own(record.highlightId).tapId
        return replyBadges(authors, prefix: prefix, locator: base.locator, firstSlot: firstSlot)
    }

    nonisolated static func replyBadges(
        _ authors: [AnnotationThreadAuthor], prefix: String, locator: ReadiumShared.Locator, firstSlot: Int
    ) -> [Decoration] {
        authors.enumerated().map { index, author in
            Decoration(
                id: prefix + replyBadgeInfix + String(index) + ReadiumTeammateBadge.suffix, locator: locator,
                style: .init(id: ReadiumTeammateBadge.styleId, config: ReadiumTeammateBadge.Config(
                    initial: author.initial, hex: TeammateColor.hex(forSlot: author.colorSlot), activable: true,
                    slot: firstSlot + index)))
        }
    }

    /// The tinted highlight (one decoration per segment) plus a badge, or none when
    /// the annotation cannot be anchored.
    ///
    /// Task 0105: only the text an own highlight overlaps is passive. The quote is
    /// split at the overlaps; each segment is its own decoration anchored by its
    /// text with the rest of the quote as context, so the non-overlapped parts keep
    /// their tap target. The first segment keeps the plain decoration id; the badge
    /// (drawn at the quote's start) is tappable only when that segment is.
    nonisolated static func teammateDecorations(
        for item: TeammateAnnotationDisplay, spineHrefs: [String] = [],
        own: [(href: String, text: TeammateQuoteText)] = [],
        badgeSlot: Int = 0,
        replyBadges authors: [AnnotationThreadAuthor] = []
    ) -> [Decoration] {
        let annotation = item.annotation
        guard !annotation.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let stored = annotation.href else { return [] }
        let href = resolveHref(stored, against: spineHrefs) ?? stored
        guard let relative = RelativeURL(path: href) else { return [] }
        let hex = TeammateColor.hex(forSlot: item.member.colorSlot)
        let quote = TeammateQuoteText(annotation.quote)
        let overlapping = own.filter { $0.href == href }.map(\.text)
        let segments = TeammateQuoteText.segments(of: quote, passive: quote.overlaps(with: overlapping))

        func locator(_ segment: TeammateQuoteText.Segment?) -> ReadiumShared.Locator {
            let text: ReadiumShared.Locator.Text
            if let segment, segments.count > 1 {
                let before = (annotation.textBefore ?? "") + quote.text(0..<segment.range.lowerBound)
                let after = quote.text(segment.range.upperBound..<quote.originalCount) + (annotation.textAfter ?? "")
                text = .init(after: after.isEmpty ? nil : after, before: before.isEmpty ? nil : before,
                             highlight: quote.text(segment.range))
            } else {
                text = .init(after: annotation.textAfter, before: annotation.textBefore, highlight: annotation.quote)
            }
            return ReadiumShared.Locator(
                href: relative, mediaType: .xhtml, locations: .init(progression: annotation.progression), text: text)
        }

        var decorations = segments.enumerated().map { index, segment in
            Decoration(
                id: index == 0 ? item.decorationId : item.decorationId + Self.partSuffix + String(index),
                locator: locator(segment),
                style: .init(id: ReadiumTeammateHighlight.styleId,
                             config: ReadiumTeammateHighlight.Config(hex: hex, activable: segment.active)))
        }
        decorations.append(Decoration(
            id: item.decorationId + ReadiumTeammateBadge.suffix, locator: locator(nil),
            style: .init(id: ReadiumTeammateBadge.styleId, config: ReadiumTeammateBadge.Config(
                // Task 0164: always tappable, so a teammate highlight fully covered by
                // another annotation can still be reached; the tap lists everything there.
                initial: item.member.initial, hex: hex, activable: true, slot: badgeSlot))))
        // Task 0227: "s" becomes "s e": the repliers' badges, side by side after the root's.
        decorations += replyBadges(authors, prefix: item.decorationId, locator: locator(nil), firstSlot: badgeSlot + 1)
        return decorations
    }

    /// Task 0164: for each teammate annotation, how many earlier ones share its
    /// text in the same resource. Its badge moves sideways by that many slots.
    nonisolated static func badgeSlots(
        for items: [TeammateAnnotationDisplay], spineHrefs: [String]
    ) -> [String: Int] {
        badgeSlots(for: items.map { (id: $0.id, href: $0.annotation.href, quote: $0.annotation.quote, width: 1) },
                   spineHrefs: spineHrefs)
    }

    /// Task 0227: the same, for badge groups `width` badges wide (a root and its
    /// repliers): each starts after the badges of the earlier groups sharing its text.
    nonisolated static func badgeSlots(
        for groups: [(id: String, href: String?, quote: String, width: Int)], spineHrefs: [String]
    ) -> [String: Int] {
        let prepared: [(id: String, href: String?, text: TeammateQuoteText, width: Int)] = groups.map {
            let href = $0.href.map { resolveHref($0, against: spineHrefs) ?? $0 }
            return ($0.id, href, TeammateQuoteText($0.quote), $0.width)
        }
        var slots: [String: Int] = [:]
        for (index, item) in prepared.enumerated() where item.href != nil {
            let earlier = prepared[..<index].filter { other in
                other.href == item.href
                    && (!item.text.overlaps(with: [other.text]).isEmpty
                        || !other.text.overlaps(with: [item.text]).isEmpty)
            }
            let taken = earlier.reduce(0) { $0 + $1.width }
            if taken > 0 { slots[item.id] = min(taken, ReadiumTeammateBadge.maxSlot) }
        }
        return slots
    }

    /// Whether two quotes from the same resource can share text (see
    /// `TeammateQuoteText.overlaps(with:)`). Errs on the side of "overlaps".
    nonisolated static func quotesOverlap(_ first: String, _ second: String) -> Bool {
        !TeammateQuoteText(second).overlaps(with: [TeammateQuoteText(first)]).isEmpty
    }
}
#endif

/// A highlight quote normalised once for teammate overlap checks (task 0105).
/// Text from different devices and engines differs in typography: curly vs
/// straight quotes, dashes, soft hyphens and zero-width characters, NBSP and
/// whitespace runs. Normalising maps all of those to one form; `origins` maps each
/// normalised scalar back to the original quote so overlaps can split it.
struct TeammateQuoteText: Sendable, Equatable {
    /// A run of the original quote, tappable or passive.
    struct Segment: Equatable { let range: Range<Int>; let active: Bool }

    let normalized: [Unicode.Scalar]
    /// For each normalised scalar, its offset in `original`.
    let origins: [Int]
    private let original: [Unicode.Scalar]

    var originalCount: Int { original.count }

    init(_ text: String) {
        let scalars = Array(text.unicodeScalars)
        var out: [Unicode.Scalar] = []
        var origins: [Int] = []
        out.reserveCapacity(scalars.count)
        origins.reserveCapacity(scalars.count)
        var pendingSpace: Int?
        for (offset, scalar) in scalars.enumerated() {
            if Self.ignored.contains(scalar.value) { continue }
            if scalar.properties.isWhitespace {
                if !out.isEmpty, pendingSpace == nil { pendingSpace = offset }
                continue
            }
            if let space = pendingSpace {
                out.append(" ")
                origins.append(space)
                pendingSpace = nil
            }
            for mapped in Self.mapped(scalar) {
                out.append(mapped)
                origins.append(offset)
            }
        }
        self.normalized = out
        self.origins = origins
        self.original = scalars
    }

    /// The original text of `range` (offsets into the original quote).
    func text(_ range: Range<Int>) -> String {
        let clamped = range.clamped(to: 0..<original.count)
        var view = String.UnicodeScalarView()
        view.append(contentsOf: original[clamped])
        return String(view)
    }

    /// Original-quote ranges that any of `others` shares text with, sorted and
    /// merged: every occurrence of another inside this quote, the whole quote when
    /// another contains it, and an end of this quote that is the opposite end of
    /// another. Shared text shorter than `minimumOverlap` scalars is ignored. Linear time per pair (KMP), so long quotes stay cheap.
    func overlaps(with others: [TeammateQuoteText]) -> [Range<Int>] {
        let n = normalized.count
        guard n > 0 else { return [] }
        var found: [Range<Int>] = []
        for other in others {
            let m = other.normalized.count
            guard m > 0 else { continue }
            if m >= n, n >= Self.minimumOverlap, !Self.occurrences(of: normalized, in: other.normalized).isEmpty {
                return [0..<original.count]
            }
            // Task 0123: a very short own quote (a letter, "the") matches inside
            // almost any teammate quote, which would make all of it passive.
            if m < n, m >= Self.minimumOverlap {
                for start in Self.occurrences(of: other.normalized, in: normalized) {
                    found.append(originalRange(start..<(start + m)))
                }
            }
            // This quote's start is the other's end.
            let head = Self.matchedPrefixAtEnd(of: other.normalized, pattern: normalized)
            if head >= Self.minimumOverlap, head < n { found.append(originalRange(0..<head)) }
            // This quote's end is the other's start.
            let tail = Self.matchedPrefixAtEnd(of: normalized, pattern: other.normalized)
            if tail >= Self.minimumOverlap, tail < m { found.append(originalRange((n - tail)..<n)) }
        }
        return Self.merged(found)
    }

    /// Splits the quote into alternating active / passive segments. A gap between
    /// passive ranges that holds only whitespace or punctuation joins them, so no
    /// sliver of a tap target is left between two overlaps.
    static func segments(of quote: TeammateQuoteText, passive: [Range<Int>]) -> [Segment] {
        let count = quote.originalCount
        guard count > 0 else { return [] }
        guard !passive.isEmpty else { return [Segment(range: 0..<count, active: true)] }
        var segments: [Segment] = []
        var cursor = 0
        for range in passive {
            if range.lowerBound > cursor {
                segments.append(Segment(range: cursor..<range.lowerBound, active: true))
            }
            segments.append(Segment(range: range, active: false))
            cursor = range.upperBound
        }
        if cursor < count { segments.append(Segment(range: cursor..<count, active: true)) }
        // Blank active slivers become passive, then neighbours of one kind merge.
        var result: [Segment] = []
        for segment in segments {
            let blank = segment.active && quote.text(segment.range).unicodeScalars.allSatisfy {
                $0.properties.isWhitespace || CharacterSet.punctuationCharacters.contains($0)
                    || ignored.contains($0.value)
            }
            let current = Segment(range: segment.range, active: segment.active && !blank)
            if let last = result.last, last.active == current.active {
                result[result.count - 1] = Segment(range: last.range.lowerBound..<current.range.upperBound,
                                                   active: last.active)
            } else {
                result.append(current)
            }
        }
        return result
    }

    /// Shortest shared text that counts as an overlap (task 0123). Own quotes of 3
    /// characters or fewer cannot be told from the teammate's text by content.
    static let minimumOverlap = 4

    // MARK: - Private

    /// Soft hyphen, zero-width space / non-joiner / joiner, word joiner, BOM.
    private static let ignored: Set<UInt32> = [0x00AD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]

    private static func mapped(_ scalar: Unicode.Scalar) -> [Unicode.Scalar] {
        switch scalar.value {
        case 0x2018, 0x2019, 0x201A, 0x201B, 0x2032: ["'"]
        case 0x201C, 0x201D, 0x201E, 0x201F, 0x2033: ["\""]
        case 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015, 0x2212: ["-"]
        case 0x2026: [".", ".", "."]
        default: [scalar]
        }
    }

    private func originalRange(_ range: Range<Int>) -> Range<Int> {
        let start = origins[range.lowerBound]
        let end = range.upperBound < origins.count ? origins[range.upperBound] : original.count
        return start..<max(start, end)
    }

    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// KMP failure function.
    private static func prefixFunction(_ pattern: [Unicode.Scalar]) -> [Int] {
        var pi = [Int](repeating: 0, count: pattern.count)
        var k = 0
        for i in pattern.indices.dropFirst() {
            while k > 0, pattern[i] != pattern[k] { k = pi[k - 1] }
            if pattern[i] == pattern[k] { k += 1 }
            pi[i] = k
        }
        return pi
    }

    /// Start offsets of every occurrence of `pattern` in `text`.
    static func occurrences(of pattern: [Unicode.Scalar], in text: [Unicode.Scalar]) -> [Int] {
        guard !pattern.isEmpty, pattern.count <= text.count else { return [] }
        let pi = prefixFunction(pattern)
        var starts: [Int] = []
        var k = 0
        for (i, scalar) in text.enumerated() {
            while k > 0, scalar != pattern[k] { k = pi[k - 1] }
            if scalar == pattern[k] { k += 1 }
            if k == pattern.count {
                starts.append(i - k + 1)
                k = pi[k - 1]
            }
        }
        return starts
    }

    /// Length of the longest prefix of `pattern` that ends `text` (a whole match
    /// of `pattern` counts too).
    static func matchedPrefixAtEnd(of text: [Unicode.Scalar], pattern: [Unicode.Scalar]) -> Int {
        guard !pattern.isEmpty else { return 0 }
        let pi = prefixFunction(pattern)
        var k = 0
        for scalar in text {
            if k == pattern.count { k = pi[k - 1] }
            while k > 0, scalar != pattern[k] { k = pi[k - 1] }
            if scalar == pattern[k] { k += 1 }
        }
        return k
    }
}
