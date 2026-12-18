// Purpose: Draws teammates' read-only highlights on a PDF (task 0099). Kept apart
// from `PDFHighlightRenderer`: its own map keyed by the teammate annotation id, so
// nothing here can reach the user's highlight store, edit popover or sync queue.
// The quote is located on its page by text search; a quote that cannot be found
// is skipped (nothing drawn, no error).
//
// @coordinates-with: TeamAnnotations.swift, PDFViewBridge.swift, PDFReaderContainerView.swift

#if canImport(UIKit)
import PDFKit
import UIKit

@MainActor
final class PDFTeammateAnnotationRenderer {
    /// Annotation id -> the PDFKit annotations drawn for it.
    private(set) var annotationMap: [String: [PDFAnnotation]] = [:]
    private(set) var displays: [TeammateAnnotationDisplay] = []
    /// Task 0166: annotation id -> its initial badge, drawn last of its annotations.
    private(set) var badgeMap: [String: PDFAnnotation] = [:]
    weak var pdfView: PDFView?
    /// The user's own highlight annotations. After every redraw they are re-added so
    /// they keep drawing on top of the teammate ones (PDFKit paints in add order).
    var ownAnnotations: () -> [PDFAnnotation] = { [] }
    /// Task 0227: your highlights and their drawn annotations by id, to fold your
    /// replies into a drawn root and to badge your highlights' replies.
    var ownRecords: () -> [HighlightRecord] = { [] }
    var ownAnnotationsById: () -> [UUID: [PDFAnnotation]] = { [:] }
    /// Task 0227: told which of your replies fold into a drawn root (not drawn).
    var setOwnHidden: (Set<UUID>) -> Void = { _ in }
    /// Task 0227: you, for the badge your replies add.
    private(set) var me: TeamMember?
    /// Task 0227: the reply badges per thread root (tap id: a teammate's id or `own-<uuid>`).
    private(set) var replyBadgeMap: [String: [PDFAnnotation]] = [:]

    /// Located line rects per annotation id, so a redraw never searches again.
    private struct Located { let quote: String; let page: Int; let document: ObjectIdentifier; let rects: [CGRect] }
    private var located: [String: Located] = [:]
    /// Text left edge per page for the current `refresh`.
    private var textLeftCache: [ObjectIdentifier: CGFloat?] = [:]

    /// Hit-test slop in page points, so a thin line is still tappable.
    static let tapSlop: CGFloat = 4

    /// Replaces the set to draw. Empty clears everything.
    func setDisplays(_ items: [TeammateAnnotationDisplay], me: TeamMember? = nil) {
        guard items != displays || me != self.me else { return }
        displays = items
        self.me = me
        refresh()
    }

    /// Task 0227: the drawn spot of a teammate's highlight as a PDF anchor, so a
    /// reply to it is drawn in the same place when its root is gone.
    func anchor(forTeammateId id: String) -> AnnotationAnchor? {
        guard let spot = located[id], !spot.rects.isEmpty, let document = pdfView?.document,
              ObjectIdentifier(document) == spot.document, let page = document.page(at: spot.page) else { return nil }
        let rects = PDFAnnotationBridge.normalizeRects(spot.rects, pageBounds: page.bounds(for: .mediaBox))
        return rects.isEmpty ? nil : .pdf(page: spot.page, rects: rects)
    }

    /// Redraws against the document that is loaded now (call again once it loads).
    func refresh() {
        clear()
        textLeftCache = [:]
        // Task 0227: one highlight per thread whose root is here.
        let plan = AnnotationThreads.renderPlan(own: ownRecords(), teammates: displays, me: me)
        setOwnHidden(plan.hiddenOwn)
        guard let document = pdfView?.document, !displays.isEmpty else { located = [:]; return }
        let documentId = ObjectIdentifier(document)
        let liveIds = Set(displays.map(\.id))
        located = located.filter { liveIds.contains($0.key) && $0.value.document == documentId }
        var pageText: [Int: NSString] = [:]
        for item in displays {
            guard let pageIndex = item.annotation.page, pageIndex >= 0, pageIndex < document.pageCount,
                  let page = document.page(at: pageIndex) else { continue }
            let quote = item.annotation.quote
            if located[item.id]?.quote != quote || located[item.id]?.page != pageIndex {
                if pageText[pageIndex] == nil { pageText[pageIndex] = (page.string ?? "") as NSString }
                let rects = lineRects(for: quote, on: page, text: pageText[pageIndex] ?? "")
                located[item.id] = Located(quote: quote, page: pageIndex, document: documentId, rects: rects)
            }
            guard !plan.hiddenTeammates.contains(item.id) else { continue }
            let drawn = draw(item, rects: located[item.id]?.rects ?? [], on: page, textLeft: textLeft(of: page))
            if !drawn.isEmpty { annotationMap[item.id] = drawn }
            if let badge = drawn.last, drawn.count > 1 {
                badgeMap[item.id] = badge
                let authors = plan.replyBadges[.teammate(item.id)] ?? []
                replyBadgeMap[item.id] = drawReplyBadges(authors, after: badge.bounds, slot: 1, on: page)
            }
        }
        // Your highlights that teammates (or you) replied to get the repliers' badges.
        let own = ownAnnotationsById()
        for (source, authors) in plan.replyBadges {
            guard case .own(let id) = source, let first = own[id]?.first, let page = first.page else { continue }
            let origin = Self.badgeFrame(besideLine: first.bounds, textLeft: textLeft(of: page), pageBounds: page.bounds(for: .cropBox))
            replyBadgeMap[source.tapId] = drawReplyBadges(authors, after: origin, slot: 0, on: page)
        }
        raiseOwnAnnotations()
    }

    /// Task 0229: a badge sits in the page's left margin, level with the quote's first
    /// line: right of the page edge, left of the page's text (`textLeft`) when the
    /// margin is wide enough, and always inside the page bounds, so never over the
    /// previous line and never clipped at the top.
    nonisolated static let badgeSide: CGFloat = 12
    nonisolated static let maxProbedCharacters = 20_000

    nonisolated static func badgeFrame(besideLine line: CGRect, textLeft: CGFloat?, pageBounds: CGRect) -> CGRect {
        let width = badgeSide + 2
        var x = (textLeft ?? line.minX) - width - 2
        x = min(max(x, pageBounds.minX), pageBounds.maxX - width)
        let y = min(max(line.midY - badgeSide / 2, pageBounds.minY), pageBounds.maxY - badgeSide)
        return CGRect(x: x, y: y, width: width, height: badgeSide)
    }

    /// Left edge of the page's text (the smallest line start), nil for a page without text.
    private func textLeft(of page: PDFPage) -> CGFloat? {
        if let cached = textLeftCache[ObjectIdentifier(page)] { return cached }
        // Per character: `selectionsByLine` can answer with whole-paragraph rects.
        var left: CGFloat?
        for index in 0..<min(page.numberOfCharacters, Self.maxProbedCharacters) {
            let rect = page.characterBounds(at: index)
            guard rect.size.width > 0, rect.size.height > 0, !rect.isNull, !rect.isInfinite else { continue }
            left = min(left ?? rect.minX, rect.minX)
        }
        textLeftCache[ObjectIdentifier(page)] = .some(left)
        return left
    }

    /// Badges stacked down the margin from `slot` places below `base` (the root's badge).
    private func drawReplyBadges(
        _ authors: [AnnotationThreadAuthor], after base: CGRect, slot: Int, on page: PDFPage
    ) -> [PDFAnnotation] {
        let frames = Self.replyFrames(
            base: base, slot: slot, count: authors.count, pageBounds: page.bounds(for: .cropBox))
        return authors.enumerated().map { index, author in
            let badge = makeBadge(author.initial, hex: TeammateColor.hex(forSlot: author.colorSlot), frame: frames[index])
            page.addAnnotation(badge)
            return badge
        }
    }

    /// Task 0229: frames for `count` reply badges starting `slot` places from `base`.
    /// They stack down the margin (PDF y is up); when the stack would run past the
    /// page's bottom edge it stacks upward from the root instead, so no reply is
    /// clipped off the page. Each frame is also clamped inside the page.
    nonisolated static func replyFrames(base: CGRect, slot: Int, count: Int, pageBounds: CGRect) -> [CGRect] {
        guard count > 0 else { return [] }
        let step = base.height + 2
        let lowest = base.minY - CGFloat(slot + count - 1) * step
        let direction: CGFloat = lowest >= pageBounds.minY ? -1 : 1
        return (0..<count).map { index in
            var frame = base.offsetBy(dx: 0, dy: direction * CGFloat(slot + index) * step)
            frame.origin.y = min(max(frame.minY, pageBounds.minY), pageBounds.maxY - frame.height)
            return frame
        }
    }

    private func makeBadge(_ initial: String, hex: UInt32, frame: CGRect) -> PDFAnnotation {
        let badge = PDFTeammateBadgeAnnotation(bounds: frame, forType: .freeText, withProperties: nil)
        badge.contents = initial
        badge.font = .systemFont(ofSize: 8, weight: .semibold)
        badge.fontColor = .white
        badge.color = UIColor(hex: hex)
        badge.alignment = .center
        badge.border = nil
        return badge
    }

    private func raiseOwnAnnotations() {
        for annotation in ownAnnotations() {
            guard let page = annotation.page else { continue }
            page.removeAnnotation(annotation)
            page.addAnnotation(annotation)
        }
    }

    func clear() {
        for (_, annotations) in annotationMap {
            for annotation in annotations { annotation.page?.removeAnnotation(annotation) }
        }
        annotationMap = [:]
        badgeMap = [:]
        for annotation in replyBadgeMap.values.joined() { annotation.page?.removeAnnotation(annotation) }
        replyBadgeMap = [:]
    }

    /// Task 0166: the teammate whose badge is under a page point (exact bounds, no
    /// slop, so text next to a badge still reaches what is drawn there). The badge
    /// drawn last wins, as it is the one on top.
    func badgeHit(atPagePoint point: CGPoint, onPage page: PDFPage) -> (id: String, rect: CGRect)? {
        var hit: (id: String, rect: CGRect)?
        for item in displays {
            guard let badge = badgeMap[item.id], badge.page === page, badge.bounds.contains(point) else { continue }
            hit = (item.id, badge.bounds)
        }
        // Task 0227: a reply badge opens its root's thread (drawn after, so on top).
        for (root, badges) in replyBadgeMap {
            if let badge = badges.first(where: { $0.page === page && $0.bounds.contains(point) }) {
                hit = (root, badge.bounds)
            }
        }
        return hit
    }

    /// The teammate annotation under a page point, if any (the first match in no set order).
    /// Badges count too, so a lone badge tap opens its card.
    func annotationId(atPagePoint point: CGPoint, onPage page: PDFPage) -> (id: String, rect: CGRect)? {
        for (id, annotations) in annotationMap {
            for annotation in annotations where annotation.page === page {
                if annotation.bounds.insetBy(dx: -Self.tapSlop, dy: -Self.tapSlop).contains(point) {
                    return (id, annotation.bounds)
                }
            }
        }
        return nil
    }

    /// Every teammate highlight under a page point. Sorted by id. Badges are left
    /// out (task 0166): a tap on a badge opens its own card first (`badgeHit`), and
    /// a tap beside one is about the text there.
    func annotationIds(atPagePoint point: CGPoint, onPage page: PDFPage) -> [String] {
        annotationMap.compactMap { id, annotations -> String? in
            let badge = badgeMap[id]
            return annotations.contains {
                $0 !== badge && $0.page === page
                    && $0.bounds.insetBy(dx: -Self.tapSlop, dy: -Self.tapSlop).contains(point)
            } ? id : nil
        }.sorted()
    }

    // MARK: Drawing

    private func draw(
        _ item: TeammateAnnotationDisplay, rects: [CGRect], on page: PDFPage, textLeft: CGFloat?
    ) -> [PDFAnnotation] {
        guard !rects.isEmpty else { return [] }
        let base = UIColor(hex: TeammateColor.hex(forSlot: item.member.colorSlot))
        var drawn: [PDFAnnotation] = []
        for rect in rects {
            let highlight = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            highlight.color = base.withAlphaComponent(0.30)
            page.addAnnotation(highlight)
            drawn.append(highlight)
        }
        if let first = rects.first {
            let badge = makeBadge(
                item.member.initial, hex: TeammateColor.hex(forSlot: item.member.colorSlot),
                frame: Self.badgeFrame(besideLine: first, textLeft: textLeft, pageBounds: page.bounds(for: .cropBox)))
            page.addAnnotation(badge)
            drawn.append(badge)
        }
        return drawn
    }

    /// Longest quote prefix (normalised scalars) that is matched, so long quotes still anchor.
    nonisolated static let maxNeedleScalars = 160

    /// Per-line rects of the quote on `page`. Matches against a normalised copy of the
    /// page text (curly quotes, NBSP, whitespace runs and line breaks folded, as on the
    /// EPUB side); falls back to PDFKit's own search when that finds nothing.
    private func lineRects(for quote: String, on page: PDFPage, text: NSString) -> [CGRect] {
        let selection: PDFSelection?
        if let range = Self.matchRange(of: quote, in: text as String) {
            selection = page.selection(for: range)
        } else {
            selection = Self.findStringSelection(for: quote, on: page)
        }
        guard let match = selection else { return [] }
        return match.selectionsByLine().compactMap { line -> CGRect? in
            guard line.pages.contains(where: { $0 === page }) else { return nil }
            let rect = line.bounds(for: page)
            return rect.isEmpty || rect.isNull || rect.isInfinite ? nil : rect
        }
    }

    /// Fallback: a raw, per-page search of the page's own text (never other pages).
    static func findStringSelection(for quote: String, on page: PDFPage) -> PDFSelection? {
        let needle = String(quote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNeedleScalars))
        guard !needle.isEmpty, let pageText = page.string else { return nil }
        let range = (pageText as NSString).range(
            of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
        return range.location == NSNotFound ? nil : page.selection(for: range)
    }

    /// A text folded for matching, one combining sequence (a base scalar plus its
    /// marks) at a time so canonical reordering of marks works: NFKD, case-folded
    /// (ß/SS, ligatures, width variants agree), combining accents dropped.
    /// `owner[i]` is the sequence that `scalars[i]` came from; `first`/`last` are that
    /// sequence's first and last normalised-scalar indexes.
    private struct Folded {
        var scalars: [Unicode.Scalar] = []
        var owner: [Int] = []
        var first: [Int] = []
        var last: [Int] = []
        init(_ text: TeammateQuoteText, limit: Int = .max) {
            let source = Array(text.normalized.prefix(limit))
            var index = 0
            while index < source.count {
                var end = index + 1
                while end < source.count, Self.isMark(source[end]) { end += 1 }
                var view = String.UnicodeScalarView()
                view.append(contentsOf: source[index..<end])
                let pieces = String(view).decomposedStringWithCompatibilityMapping
                    .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).unicodeScalars
                for piece in pieces where !(0x0300...0x036F).contains(piece.value) {
                    scalars.append(piece)
                    owner.append(first.count)
                }
                first.append(index)
                last.append(end - 1)
                index = end
            }
        }
        static func isMark(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: true
            default: scalar.properties.canonicalCombiningClass.rawValue != 0
            }
        }
    }

    /// UTF-16 range in `text` of the first match of the (normalised, 160-scalar
    /// prefix of the) quote, compared case-, accent- and canonical-form-insensitively.
    /// The range covers exactly the matched original characters. Nil if absent.
    nonisolated static func matchRange(of quote: String, in text: String) -> NSRange? {
        let needle = Folded(TeammateQuoteText(quote), limit: maxNeedleScalars)
        guard !needle.scalars.isEmpty else { return nil }
        let page = TeammateQuoteText(text)
        let hay = Folded(page)
        // A match must start at the first folded piece of a page scalar and end at the last.
        let start = TeammateQuoteText.occurrences(of: needle.scalars, in: hay.scalars).first { begin in
            let end = begin + needle.scalars.count - 1
            return (begin == 0 || hay.owner[begin - 1] != hay.owner[begin])
                && (end == hay.owner.count - 1 || hay.owner[end + 1] != hay.owner[end])
        }
        guard let begin = start else { return nil }
        let scalars = Array(text.unicodeScalars)
        let first = page.origins[hay.first[hay.owner[begin]]]
        var last = page.origins[hay.last[hay.owner[begin + needle.scalars.count - 1]]]
        guard first < scalars.count, last < scalars.count else { return nil }
        // Keep the marks that follow the last character in the selection.
        while last + 1 < scalars.count, Folded.isMark(scalars[last + 1]) { last += 1 }
        var offsets: [Int] = [0]
        offsets.reserveCapacity(scalars.count + 1)
        for scalar in scalars { offsets.append(offsets[offsets.count - 1] + String(scalar).utf16.count) }
        return NSRange(location: offsets[first], length: offsets[last + 1] - offsets[first])
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#endif


/// Task 0230: a `.freeText` annotation draws its text from the top of its frame, so the initial
/// sat high. This draws the fill and the initial itself, centred on the glyph's own height.
/// Type, bounds and contents are unchanged, so hit-testing and tests see the same annotation.
final class PDFTeammateBadgeAnnotation: PDFAnnotation {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let initial = contents, !initial.isEmpty else { return super.draw(with: box, in: context) }
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        context.saveGState()
        defer { context.restoreGState() }
        color.setFill()
        context.fill(bounds)
        let font = self.font ?? UIFont.systemFont(ofSize: 8, weight: .semibold)
        let text = NSAttributedString(
            string: initial, attributes: [.font: font, .foregroundColor: fontColor ?? UIColor.white])
        let size = text.size()
        // The page context is y-up; flip locally so UIKit text draws upright.
        context.translateBy(x: bounds.minX, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        // Centre the cap-height box (what the eye reads as the letter) rather than the line box.
        let top = (bounds.height - font.capHeight) / 2 - (font.ascender - font.capHeight)
        text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: top))
    }
}
