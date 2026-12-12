// Purpose: Tests for HighlightRenderer adapters (Phase R4a).
// Validates PDFHighlightRenderer behavior in isolation.
//
// @coordinates-with: PDFHighlightRenderer.swift, HighlightRenderer.swift

#if canImport(UIKit)
import Testing
import Foundation
import PDFKit
@testable import Shpindle

// MARK: - Helpers

private let testFP = DocumentFingerprint(
    contentSHA256: "renderer_test_sha256_000000000000000000000000000000000000",
    fileByteCount: 100,
    format: .txt
)

private func makeLocator(
    start: Int, end: Int
) -> Locator {
    Locator(
        bookFingerprint: testFP,
        href: nil, progression: nil, totalProgression: nil, cfi: nil, page: nil,
        charOffsetUTF16: nil,
        charRangeStartUTF16: start, charRangeEndUTF16: end,
        textQuote: nil, textContextBefore: nil, textContextAfter: nil
    )
}

private func makeRecord(
    id: UUID = UUID(),
    start: Int = 0,
    end: Int = 10,
    anchor: AnnotationAnchor? = nil,
    color: String = "yellow"
) -> HighlightRecord {
    HighlightRecord(
        highlightId: id,
        locator: makeLocator(start: start, end: end),
        anchor: anchor,
        profileKey: "test-key",
        selectedText: "test text",
        color: color,
        note: nil,
        createdAt: Date(),
        updatedAt: Date()
    )
}

// MARK: - PDFHighlightRenderer Tests

@Suite("PDFHighlightRenderer")
struct PDFHighlightRendererTests {

    @Test @MainActor func applyTracksAnnotationInMap() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        renderer.setDocument(doc)

        let anchor = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        )
        let id = UUID()
        let record = makeRecord(id: id, anchor: anchor)

        renderer.apply(record: record)

        #expect(renderer.annotationMap[id] != nil)
        #expect(renderer.annotationMap[id]?.isEmpty == false)
    }

    @Test @MainActor func removeDeletesFromMapAndPage() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        renderer.setDocument(doc)

        let anchor = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        )
        let id = UUID()
        renderer.apply(record: makeRecord(id: id, anchor: anchor))
        let annotationCountBefore = page.annotations.count

        renderer.remove(id: id)

        #expect(renderer.annotationMap[id] == nil)
        #expect(page.annotations.count < annotationCountBefore)
    }

    @Test @MainActor func removeUnknownIdIsNoOp() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        renderer.setDocument(doc)

        // Should not crash
        renderer.remove(id: UUID())
        #expect(renderer.annotationMap.isEmpty)
    }

    @Test @MainActor func restorePopulatesAnnotationMap() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        renderer.setDocument(doc)

        let id1 = UUID()
        let id2 = UUID()
        let anchor1 = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        )
        let anchor2 = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.05)]
        )
        let records = [
            makeRecord(id: id1, anchor: anchor1),
            makeRecord(id: id2, anchor: anchor2),
        ]

        renderer.restore(records: records)

        #expect(renderer.annotationMap.count == 2)
        #expect(renderer.annotationMap[id1] != nil)
        #expect(renderer.annotationMap[id2] != nil)
    }

    @Test @MainActor func setDocumentOnlyResetsOnNewDocument() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        renderer.setDocument(doc)

        let anchor = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        )
        renderer.apply(record: makeRecord(id: UUID(), anchor: anchor))
        #expect(!renderer.annotationMap.isEmpty)

        // Re-set same document — should NOT clear map
        renderer.setDocument(doc)
        #expect(!renderer.annotationMap.isEmpty)

        // Set different document — should clear map
        let newDoc = PDFDocument()
        renderer.setDocument(newDoc)
        #expect(renderer.annotationMap.isEmpty)
    }

    @Test @MainActor func applyWithoutDocumentIsNoOp() {
        let renderer = PDFHighlightRenderer()
        // No document set
        let anchor = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        )
        renderer.apply(record: makeRecord(anchor: anchor))

        #expect(renderer.annotationMap.isEmpty)
    }

    @Test @MainActor func applyWithoutAnchorIsNoOp() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        renderer.setDocument(doc)

        renderer.apply(record: makeRecord()) // no anchor

        #expect(renderer.annotationMap.isEmpty)
    }

    @Test @MainActor func createThenDeleteRoundTrip() {
        let renderer = PDFHighlightRenderer()
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        renderer.setDocument(doc)

        let id = UUID()
        let anchor = AnnotationAnchor.pdf(
            page: 0, rects: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        )
        renderer.apply(record: makeRecord(id: id, anchor: anchor))
        #expect(!renderer.annotationMap.isEmpty)

        renderer.remove(id: id)
        #expect(renderer.annotationMap.isEmpty)
    }
}
#endif
