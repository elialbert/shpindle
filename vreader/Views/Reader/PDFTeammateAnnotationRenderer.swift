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
    private var displays: [TeammateAnnotationDisplay] = []
    weak var pdfView: PDFView?

    /// Hit-test slop in page points, so a thin line is still tappable.
    static let tapSlop: CGFloat = 4

    /// Replaces the set to draw. Empty clears everything.
    func setDisplays(_ items: [TeammateAnnotationDisplay]) {
        guard items != displays else { return }
        displays = items
        refresh()
    }

    /// Redraws against the document that is loaded now (call again once it loads).
    func refresh() {
        clear()
        guard let document = pdfView?.document, !displays.isEmpty else { return }
        for item in displays {
            guard let pageIndex = item.annotation.page, pageIndex >= 0, pageIndex < document.pageCount,
                  let page = document.page(at: pageIndex) else { continue }
            let drawn = draw(item, on: page, in: document)
            if !drawn.isEmpty { annotationMap[item.id] = drawn }
        }
    }

    func clear() {
        for (_, annotations) in annotationMap {
            for annotation in annotations { annotation.page?.removeAnnotation(annotation) }
        }
        annotationMap = [:]
    }

    /// The teammate annotation under a page point, nearest first, if any.
    func annotationId(atPagePoint point: CGPoint, onPage page: PDFPage) -> (id: String, rect: CGRect)? {
        for (id, annotations) in annotationMap {
            for annotation in annotations where annotation.page === page && annotation.type != "FreeText" {
                if annotation.bounds.insetBy(dx: -Self.tapSlop, dy: -Self.tapSlop).contains(point) {
                    return (id, annotation.bounds)
                }
            }
        }
        return nil
    }

    // MARK: Drawing

    private func draw(_ item: TeammateAnnotationDisplay, on page: PDFPage, in document: PDFDocument) -> [PDFAnnotation] {
        let rects = lineRects(for: item.annotation.quote, on: page, in: document)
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
            let side: CGFloat = 12
            let badge = PDFAnnotation(
                bounds: CGRect(x: first.minX - 3, y: first.maxY - 1, width: side + 2, height: side),
                forType: .freeText, withProperties: nil)
            badge.contents = item.member.initial
            badge.font = .systemFont(ofSize: 8, weight: .semibold)
            badge.fontColor = .white
            badge.color = base
            badge.alignment = .center
            badge.border = nil
            page.addAnnotation(badge)
            drawn.append(badge)
        }
        return drawn
    }

    /// Per-line rects of the quote on `page`. Long quotes search on a leading slice.
    private func lineRects(for quote: String, on page: PDFPage, in document: PDFDocument) -> [CGRect] {
        let needle = String(quote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !needle.isEmpty else { return [] }
        let matches = document.findString(needle, withOptions: [.caseInsensitive])
        guard let match = matches.first(where: { $0.pages.contains(where: { $0 === page }) }) else { return [] }
        return match.selectionsByLine().compactMap { line -> CGRect? in
            guard line.pages.contains(where: { $0 === page }) else { return nil }
            let rect = line.bounds(for: page)
            return rect.isEmpty || rect.isNull || rect.isInfinite ? nil : rect
        }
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
