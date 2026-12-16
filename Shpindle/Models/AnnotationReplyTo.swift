// Purpose: Task 0227 — what a reply points at (booksync `reply_to`): the root
// annotation's author and id. A reply is the user's own highlight; nothing is
// ever written to the row it answers. Immutable after create.
//
// @coordinates-with: HighlightReplyLink.swift, HighlightRecord.swift,
//   AnnotationThreads.swift, ShpindexAnnotationSync.swift

import Foundation

struct AnnotationReplyTo: Sendable, Hashable, Codable {
    /// Server user id of the root's author, lowercased.
    let userId: String
    /// The root annotation's id, lowercased.
    let annotationId: String

    /// Nil unless both ids are UUIDs (the server rejects anything else).
    init?(userId: String, annotationId: String) {
        guard let user = UUID(uuidString: userId), let annotation = UUID(uuidString: annotationId) else { return nil }
        self.userId = user.uuidString.lowercased()
        self.annotationId = annotation.uuidString.lowercased()
    }

    /// The wire object `{"user_id": …, "annotation_id": …}`; nil for anything else
    /// (null, a half-set or non-UUID reference).
    init?(wire value: Any?) {
        guard let object = value as? [String: Any],
              let user = object["user_id"] as? String, let annotation = object["annotation_id"] as? String,
              user.utf8.count <= 64, annotation.utf8.count <= 64 else { return nil }
        self.init(userId: user, annotationId: annotation)
    }

    var wireObject: [String: String] { ["user_id": userId, "annotation_id": annotationId] }

    // Decoding goes through the validating init, so a tampered cache cannot carry odd ids.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let value = AnnotationReplyTo(
            userId: try container.decode(String.self, forKey: .userId),
            annotationId: try container.decode(String.self, forKey: .annotationId)
        ) else {
            throw DecodingError.dataCorruptedError(forKey: .userId, in: container, debugDescription: "not UUIDs")
        }
        self = value
    }

    private enum CodingKeys: String, CodingKey { case userId, annotationId }
}
