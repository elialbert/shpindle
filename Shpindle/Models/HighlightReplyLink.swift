// Purpose: Task 0227 — the `reply_to` of one of the user's highlights, kept in its
// own entity keyed by the highlight id. A separate entity keeps SchemaV18 additive:
// putting the columns on `Highlight` would change the model every schema from V13
// to V17 shares and need frozen copies of Book and its relations.
//
// Key decisions:
// - Set once, when the reply is created here or pulled; `reply_to` is immutable on
//   the server, so it is never edited.
// - Deleted with its highlight where the highlight is deleted by id. A link left
//   behind by a cascade (book removed) is harmless: links are only read by the
//   ids of highlights that exist, and a highlight id is never reused for another
//   row.
//
// @coordinates-with: AnnotationReplyTo.swift, SchemaV18.swift,
//   PersistenceActor+HighlightReplies.swift

import Foundation
import SwiftData

@Model
final class HighlightReplyLink {
    @Attribute(.unique) var highlightId: UUID
    var replyToUserId: String
    var replyToAnnotationId: String
    var createdAt: Date

    init(highlightId: UUID, replyTo: AnnotationReplyTo, createdAt: Date = Date()) {
        self.highlightId = highlightId
        self.replyToUserId = replyTo.userId
        self.replyToAnnotationId = replyTo.annotationId
        self.createdAt = createdAt
    }

    var replyTo: AnnotationReplyTo? {
        AnnotationReplyTo(userId: replyToUserId, annotationId: replyToAnnotationId)
    }
}
