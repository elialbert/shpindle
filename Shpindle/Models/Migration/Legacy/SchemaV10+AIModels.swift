// Purpose: FROZEN legacy definitions of the retired AI entities
// (`ChapterTranslation`, SchemaV7; `ChatSession`, SchemaV9). Task 0009 removed
// every AI feature, but stores written by earlier builds still contain these
// tables, so the legacy schemas must keep describing them for SwiftData to
// recognise the store and migrate it to SchemaV11, which drops them.
//
// Rules: identical stored shape to the pre-0009 live models
// (`git show 82b507b2:Shpindle/Models/ChatSession.swift` and
// `.../ChapterTranslation.swift`). Never edit; never use from app code.
//
// @coordinates-with: SchemaV10+Models.swift, SchemaV11.swift

import Foundation
import SwiftData

extension SchemaV10 {

    @Model
    final class ChapterTranslation {
        @Attribute(.unique) var lookupKey: String
        var bookFingerprintKey: String
        var unitStorageKey: String
        var targetLanguage: String
        var providerProfileID: UUID
        var promptVersion: String
        var translatedJSON: String
        var sourceParagraphCount: Int
        var createdAt: Date

        init(
            lookupKey: String,
            bookFingerprintKey: String,
            unitStorageKey: String,
            targetLanguage: String,
            providerProfileID: UUID,
            promptVersion: String,
            translatedJSON: String,
            sourceParagraphCount: Int,
            createdAt: Date = Date()
        ) {
            self.lookupKey = lookupKey
            self.bookFingerprintKey = bookFingerprintKey
            self.unitStorageKey = unitStorageKey
            self.targetLanguage = targetLanguage
            self.providerProfileID = providerProfileID
            self.promptVersion = promptVersion
            self.translatedJSON = translatedJSON
            self.sourceParagraphCount = sourceParagraphCount
            self.createdAt = createdAt
        }
    }

    @Model
    final class ChatSession {
        @Attribute(.unique) var sessionId: UUID
        var bookFingerprintKey: String
        var title: String
        /// JSON-encoded message payload (opaque here; the AI code that read it is gone).
        var messagesData: Data?
        var lastMessageSnippet: String
        var messageCount: Int
        var createdAt: Date
        var updatedAt: Date
        var book: Book?

        init(
            sessionId: UUID = UUID(),
            bookFingerprintKey: String,
            title: String = "New conversation",
            messagesData: Data? = nil,
            lastMessageSnippet: String = "",
            messageCount: Int = 0,
            createdAt: Date = Date()
        ) {
            self.sessionId = sessionId
            self.bookFingerprintKey = bookFingerprintKey
            self.title = title
            self.messagesData = messagesData
            self.lastMessageSnippet = lastMessageSnippet
            self.messageCount = messageCount
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }
}
