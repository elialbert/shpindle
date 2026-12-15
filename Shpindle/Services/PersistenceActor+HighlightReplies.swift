// Purpose: Task 0227 — replies to a highlight. A reply is the user's own highlight
// (the root's locator, quote and colour copied, the reply text as its note) with a
// `HighlightReplyLink` naming the root. Queued for push like any new highlight;
// the create op carries `reply_to`.
//
// @coordinates-with: HighlightReplyLink.swift, PersistenceActor+Highlights.swift,
//   PersistenceActor+ShpindexAnnotations.swift, AnnotationThreadSheet.swift

import Foundation
import SwiftData

/// Creates replies. Separate from `HighlightPersisting` so its test doubles need not.
protocol HighlightReplyPersisting: Sendable {
    /// Adds a reply highlight to the book. Never de-duplicated against other rows:
    /// every reply is its own annotation, even at the same spot.
    func addReplyHighlight(
        replyTo: AnnotationReplyTo, locator: Locator, anchor: AnnotationAnchor?,
        selectedText: String, color: String, note: String, toBookWithKey key: String
    ) async throws -> HighlightRecord
}

extension PersistenceActor: HighlightReplyPersisting {

    func addReplyHighlight(
        replyTo: AnnotationReplyTo, locator: Locator, anchor: AnnotationAnchor?,
        selectedText: String, color: String, note: String, toBookWithKey key: String
    ) async throws -> HighlightRecord {
        guard locator.bookFingerprint.canonicalKey == key else {
            throw PersistenceError.recordNotFound("Locator fingerprint does not match book key")
        }
        let locator = locator.repairedForCanonicalization()
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
        descriptor.fetchLimit = 1
        guard let book = try context.fetch(descriptor).first else { throw ImportError.bookNotFound(key) }

        let highlight = Highlight(
            locator: locator, selectedText: selectedText, color: color, note: note, anchor: anchor)
        highlight.book = book
        book.highlights.append(highlight)
        context.insert(highlight)
        context.insert(HighlightReplyLink(highlightId: highlight.highlightId, replyTo: replyTo))
        queueAnnotationChange(id: highlight.highlightId, kind: .highlight, book: book, fields: [], in: context)
        try context.save()
        postAnnotationsDidChange()
        postShpindexAnnotationChange()
        return highlightToRecord(highlight, replyTo: replyTo)
    }

    /// The `reply_to` of each id that has one, in one fetch per 400 ids.
    func replyLinks(for ids: [UUID], in context: ModelContext) throws -> [UUID: AnnotationReplyTo] {
        var result: [UUID: AnnotationReplyTo] = [:]
        for start in stride(from: 0, to: ids.count, by: 400) {
            let chunk = Array(ids[start..<min(start + 400, ids.count)])
            for link in try context.fetch(FetchDescriptor<HighlightReplyLink>(
                predicate: #Predicate { chunk.contains($0.highlightId) }
            )) {
                if let value = link.replyTo { result[link.highlightId] = value }
            }
        }
        return result
    }

    func deleteReplyLink(highlightId id: UUID, in context: ModelContext) throws {
        for link in try context.fetch(FetchDescriptor<HighlightReplyLink>(
            predicate: #Predicate { $0.highlightId == id }
        )) { context.delete(link) }
    }
}
