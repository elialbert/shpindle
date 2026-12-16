// Purpose: HighlightRenderer adapter for PDF format (Phase R4a).
// Translates highlight operations into PDFAnnotation create/remove calls.
// Maintains a highlightId → [PDFAnnotation] mapping needed for deletion
// (PDFKit has no lookup-by-ID API).
//
// Key decisions:
// - Delegates to PDFAnnotationBridge for annotation creation and rect handling.
// - annotationMap retains the ID → annotations mapping so remove(id:) can
//   find and delete the correct annotations (fixes bug #87).
// - setDocument() must be called after the PDF loads, before any operations.
// - Weak reference to PDFDocument to avoid retain cycles with PDFView.
//
// @coordinates-with: HighlightRenderer.swift, PDFAnnotationBridge.swift,
//   PDFReaderContainerView.swift, PDFViewBridge.swift,
//   HighlightCoordinator.swift

#if canImport(UIKit)
import Foundation
import PDFKit

/// Highlight renderer for PDF format.
/// Creates/removes PDFAnnotation objects and tracks them by highlight ID.
@MainActor
final class PDFHighlightRenderer: HighlightRenderer {
    /// PDF document reference. Set after document loads via `setDocument(_:)`.
    private(set) weak var document: PDFDocument?

    /// Maps highlight IDs to their created PDFAnnotation objects.
    /// Needed for deletion — PDFKit has no lookup-by-ID API.
    private var storedMap: [UUID: [PDFAnnotation]] = [:]

    /// The drawn highlights by id (hit tests and the overlap list read this).
    /// Task 0227: replies folded into a drawn root are kept but left out.
    var annotationMap: [UUID: [PDFAnnotation]] {
        hiddenIds.isEmpty ? storedMap : storedMap.filter { !hiddenIds.contains($0.key) }
    }

    /// Task 0227: your replies whose root is drawn (by the teammate renderer).
    private(set) var hiddenIds: Set<UUID> = []

    /// Task 0227: runs after your highlights change here (restore, apply, remove),
    /// so the teammate renderer re-folds replies into their roots. Restores finish
    /// asynchronously, after teammates (cached or polled) may already be drawn.
    var onChange: (@MainActor () -> Void)?

    /// Whether the highlight is on the page, or held off it as a folded reply.
    /// (`annotationMap` leaves folded replies out.)
    func holds(_ id: UUID) -> Bool { storedMap[id] != nil }

    /// Takes folded replies off the page (and out of hit tests) or puts them back.
    func setHidden(_ ids: Set<UUID>) {
        guard ids != hiddenIds else { return }
        let shown = hiddenIds.subtracting(ids)
        hiddenIds = ids
        for id in shown {
            for annotation in storedMap[id] ?? [] where annotation.page == nil {
                pageFor(annotation)?.addAnnotation(annotation)
            }
        }
        hideFolded()
    }

    /// The page each stored annotation was created on (PDFKit nils `page` on removal).
    private var pages: [ObjectIdentifier: PDFPage] = [:]

    private func pageFor(_ annotation: PDFAnnotation) -> PDFPage? { pages[ObjectIdentifier(annotation)] }

    private func remember(_ map: [UUID: [PDFAnnotation]]) {
        for annotation in map.values.joined() {
            if let page = annotation.page { pages[ObjectIdentifier(annotation)] = page }
        }
    }

    private func hideFolded() {
        for id in hiddenIds {
            for annotation in storedMap[id] ?? [] { annotation.page?.removeAnnotation(annotation) }
        }
    }

    /// The records behind `annotationMap`, for the overlap popover's text and notes.
    private(set) var records: [UUID: HighlightRecord] = [:]

    /// Sets the PDF document for annotation operations.
    /// Only clears the annotation map when the document identity actually changes
    /// (e.g., new file opened). Re-setting the same document is a no-op.
    func setDocument(_ document: PDFDocument) {
        guard self.document !== document else { return }
        self.document = document
        storedMap = [:]
        pages = [:]
        records = [:]
    }

    func apply(record: HighlightRecord) {
        guard let document, let anchor = record.anchor else { return }
        let annotations = PDFAnnotationBridge.createHighlightFromAnchor(
            anchor, color: record.color, in: document
        )
        if !annotations.isEmpty {
            // Drawn again (an edit, a late arrival): the old annotations go, or they stack.
            removeAnnotations(of: record.highlightId)
            storedMap[record.highlightId] = annotations
            remember([record.highlightId: annotations])
            records[record.highlightId] = record
            if hiddenIds.contains(record.highlightId) { hideFolded() }
            onChange?()
        }
    }

    func remove(id: UUID) {
        records[id] = nil
        guard storedMap[id] != nil else { return }
        removeAnnotations(of: id)
        onChange?()
    }

    /// Takes a highlight's annotations off their page and forgets them.
    private func removeAnnotations(of id: UUID) {
        guard let annotations = storedMap.removeValue(forKey: id) else { return }
        for annotation in annotations {
            annotation.page?.removeAnnotation(annotation)
            pages[ObjectIdentifier(annotation)] = nil
        }
    }

    func restore(
        records: [HighlightRecord],
        forHref href: String?,
        using evaluator: ((String) -> Void)?
    ) {
        // PDF doesn't filter by chapter and goes through PDFAnnotation,
        // not JS — both parameters are EPUB-specific; ignored here.
        _ = (href, evaluator)
        guard let document else { return }
        // A restore redraws everything: the annotations drawn so far go first, or
        // each restore (an import, a sent reply) paints another copy on the page.
        for id in Array(storedMap.keys) { removeAnnotations(of: id) }
        storedMap = PDFAnnotationBridge.restoreHighlights(
            for: document, from: records
        )
        pages = [:]
        remember(storedMap)
        hideFolded()
        self.records = Dictionary(
            records.filter { storedMap[$0.highlightId] != nil }.map { ($0.highlightId, $0) },
            uniquingKeysWith: { _, last in last })
        onChange?()
    }
}
#endif
