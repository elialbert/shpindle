// Purpose: Regression test for task 0026's open-time ink bug: existing ink did
// not show when a book opened, only after the next local stroke. SwiftUI had
// already cancelled the host's open `.task` when it reached the ink load, and
// `loadAnnotations` drops its result when its task is cancelled (so a
// superseded reload cannot overwrite a newer one). The open-time load must
// survive its caller's cancellation.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Ink load on book open (task 0026)")
@MainActor
struct InkOpenLoadTests {

    private let key = "epub:aaa:100"

    /// A store holding one committed ink record for `key`, written through a
    /// separate session as a previous reading session would have.
    private func storeWithOneRecord() async throws -> PersistenceActor {
        let container = try ModelContainer(
            for: Schema(SchemaV16.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let store = PersistenceActor(modelContainer: container)
        let writer = InkDrawingSession(store: store)
        writer.beginDrawModeSession()
        _ = try await writer.commitStroke(
            try InkStroke(flatCoordinates: [1000, 1000, 2000, 1000]),
            pageAnchor: try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.1),
            layout: try InkLayout(aspectRatio: 0.6, fontSize: 18.0),
            bookId: "book-1", bookFingerprintKey: key, fileSha256: "aaa"
        )
        return store
    }

    @Test("The open-time load fills the session even when its caller was cancelled")
    func openLoadSurvivesCallerCancellation() async throws {
        let store = try await storeWithOneRecord()
        let session = InkDrawingSession(store: store)
        let key = key
        let caller = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await session.loadAnnotationsForOpenBook(
                bookFingerprintKey: key, bookId: nil, fileSha256: "aaa")
        }
        try await caller.value
        #expect(session.ownAnnotations.count == 1)
    }

    @Test("A cancelled reload still drops its result, so a superseded reload cannot win")
    func cancelledReloadIsDropped() async throws {
        let store = try await storeWithOneRecord()
        let session = InkDrawingSession(store: store)
        let key = key
        let caller = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await session.loadAnnotations(bookFingerprintKey: key, bookId: nil, fileSha256: "aaa")
        }
        try await caller.value
        #expect(session.ownAnnotations.isEmpty)
    }
}
