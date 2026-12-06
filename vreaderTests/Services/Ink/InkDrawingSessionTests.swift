// Purpose: Unit tests for `InkDrawingSession` (session record batching, 4000-point
// rollover, color switching, undo rewrite/tombstone, reflow-aware eraser that never
// erases teammate ink) and draw-mode gesture gating (task 0023).

import Foundation
import CoreGraphics
import SwiftData
import Testing
import UIKit
@testable import vreader

@Suite("Ink drawing session, undo, eraser, and gesture gating (task 0023)")
struct InkDrawingSessionTests {

    private func makePersistence() throws -> PersistenceActor {
        let container = try ModelContainer(
            for: Schema(SchemaV12.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        return PersistenceActor(modelContainer: container)
    }

    private func sampleAnchor(progression: Double = 0.25) throws -> InkLocator {
        try InkAnchorBuilder.makeAnchor(
            href: "OEBPS/ch1.xhtml",
            progression: progression,
            totalProgression: 0.125,
            position: 10
        )
    }

    // MARK: - Session Batching, Budget Rollover & Color Switch

    @Test("Multiple strokes in one session share one ink record; color switch starts a new record")
    @MainActor
    func sessionBatchingAndColorSwitch() async throws {
        let persistence = try makePersistence()
        let session = InkDrawingSession(store: persistence)
        session.beginDrawModeSession()

        let anchor = try sampleAnchor()
        let layout = try InkLayout(aspectRatio: 0.6, fontSize: 18.0)

        let s1 = try InkStroke(flatCoordinates: [1000, 1000, 2000, 1000])
        let s2 = try InkStroke(flatCoordinates: [1000, 2000, 2000, 2000])
        let r1 = try await session.commitStroke(
            s1, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        let r2 = try await session.commitStroke(
            s2, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        #expect(r1.id == r2.id)
        #expect(r2.strokes.count == 2)
        #expect(session.ownAnnotations.count == 1)

        // Switching color transparently starts a new ink record on the same page.
        session.selectColor(.green)
        let s3 = try InkStroke(flatCoordinates: [3000, 3000, 4000, 3000])
        let r3 = try await session.commitStroke(
            s3, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        #expect(r3.id != r1.id)
        #expect(r3.color == "green")
        #expect(session.ownAnnotations.count == 2)
    }

    @Test("4000-point budget rollover transparently flushes current record and starts a new record")
    @MainActor
    func pointBudgetRolloverStartsNewRecord() async throws {
        let persistence = try makePersistence()
        let session = InkDrawingSession(store: persistence)
        session.beginDrawModeSession()

        let anchor = try sampleAnchor()
        let layout = try InkLayout(aspectRatio: 0.6, fontSize: 18.0)

        let pts3500 = (0..<3500).map { InkPoint(x: $0, y: 1000) }
        let pts600 = (0..<600).map { InkPoint(x: $0, y: 2000) }
        let first = try await session.commitStroke(
            try InkStroke(points: pts3500),
            pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        // Adding 600 points would reach 4100 > 4000 → must roll over to a new record.
        let second = try await session.commitStroke(
            try InkStroke(points: pts600),
            pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        #expect(second.id != first.id)
        #expect(session.ownAnnotations.count == 2)
        #expect(session.ownAnnotations[0].totalPoints == 3500)
        #expect(session.ownAnnotations[1].totalPoints == 600)

        let persisted = try await persistence.fetchLiveInkAnnotations(bookFingerprintKey: "epub:aaa:100")
        #expect(persisted.count == 2)
    }

    // MARK: - Undo

    @Test("Undo rewrites record when strokes remain and tombstones/deletes when last stroke removed")
    @MainActor
    func undoRewritesThenTombstones() async throws {
        let persistence = try makePersistence()
        let session = InkDrawingSession(store: persistence)
        session.beginDrawModeSession()

        let anchor = try sampleAnchor()
        let layout = try InkLayout(aspectRatio: 0.6, fontSize: 18.0)
        let s1 = try InkStroke(flatCoordinates: [1000, 1000, 4000, 1000])
        let s2 = try InkStroke(flatCoordinates: [1000, 5000, 4000, 5000])

        let rec = try await session.commitStroke(
            s1, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        _ = try await session.commitStroke(
            s2, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        #expect(session.canUndo)

        // First undo removes s2 → record stays with s1 and enqueues upsert.
        let undone1 = try await session.undoLastStroke()
        #expect(undone1)
        #expect(session.ownAnnotations.count == 1)
        #expect(session.ownAnnotations[0].strokes == [s1])

        // Second undo removes last stroke s1 → record is tombstoned & enqueues delete.
        let undone2 = try await session.undoLastStroke()
        #expect(undone2)
        #expect(session.ownAnnotations.isEmpty)
        #expect(!session.canUndo)

        let stored = try await persistence.fetchInkAnnotation(id: rec.id)
        #expect(stored?.deleted == true)
        let outbox = try await persistence.fetchPendingInkOutboxOps()
        #expect(outbox.last?.action == .delete)
        #expect(outbox.last?.annotationId == rec.id)
    }

    // MARK: - Eraser (Matching & Rotated/Reflowed Viewports + Teammate Protection)

    @Test("Eraser hits accurately on rotated/reflowed viewport, rewrites then deletes, never erases teammate ink")
    @MainActor
    func eraserReflowHitTestAndTeammateProtection() async throws {
        let persistence = try makePersistence()
        let session = InkDrawingSession(store: persistence)
        session.beginDrawModeSession()

        let anchor = try sampleAnchor()
        // Authored in portrait A_s = 0.6, width = 0.03.
        let layout = try InkLayout(aspectRatio: 0.6, fontSize: 18.0)
        let topStroke = try InkStroke(flatCoordinates: [0, 0, 10_000, 0])
        let midStroke = try InkStroke(flatCoordinates: [0, 5000, 10_000, 5000])

        let ownRec = try await session.commitStroke(
            topStroke, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        _ = try await session.commitStroke(
            midStroke, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )

        // Add read-only teammate ink at the exact same location!
        let teammateRecord = TeammateInkAnnotationRecord(
            userId: "teammate-1",
            annotationId: UUID(),
            bookId: "book-1",
            bookFingerprintKey: "epub:aaa:100",
            fileSha256: "aaa",
            locator: anchor,
            color: "pink",
            opacity: 0.35,
            width: 0.03,
            strokes: [midStroke],
            layout: layout,
            rev: 50,
            clientCreatedAt: Date(),
            createdAt: Date(),
            updatedAt: Date()
        )
        try await persistence.replaceTeammateInkSnapshot(records: [teammateRecord], cursor: "ti:1", headRev: 50)
        session.teammateAnnotations = [teammateRecord]

        // Render in landscape content box W_c = 600, H_c = 300 (dx=210, W_r=180, H_r=300, stroke_px=5.4).
        // midStroke (y=5000) maps to y=150, x in [210, 390].
        let landscapeBox = CGSize(width: 600, height: 300)

        // Dragging in the unshifted left margin (x=50, y=150) must NOT hit!
        let miss = try await session.erase(
            segmentFrom: CGPoint(x: 40, y: 150),
            to: CGPoint(x: 60, y: 150),
            contentBoxSize: landscapeBox,
            visibleOwnRecords: session.ownAnnotations,
            extraTolerancePx: 4.0
        )
        #expect(!miss)
        #expect(session.ownAnnotations[0].strokes.count == 2)

        // Dragging across rendered midStroke at (300, 145)->(300, 155) hits ONLY midStroke (rewrites record).
        let hitMid = try await session.erase(
            segmentFrom: CGPoint(x: 300, y: 145),
            to: CGPoint(x: 300, y: 155),
            contentBoxSize: landscapeBox,
            visibleOwnRecords: session.ownAnnotations,
            extraTolerancePx: 4.0
        )
        #expect(hitMid)
        #expect(session.ownAnnotations.count == 1)
        #expect(session.ownAnnotations[0].strokes == [topStroke])
        // Teammate ink at the exact same coordinates MUST be completely untouched!
        #expect(session.teammateAnnotations == [teammateRecord])
        #expect((try await persistence.fetchAllTeammateInkAnnotations()) == [teammateRecord])

        // Erasing remaining topStroke at rendered (300, 0) removes the last stroke → tombstones/deletes record.
        let hitTop = try await session.erase(
            segmentFrom: CGPoint(x: 295, y: 0),
            to: CGPoint(x: 305, y: 2),
            contentBoxSize: landscapeBox,
            visibleOwnRecords: session.ownAnnotations,
            extraTolerancePx: 4.0
        )
        #expect(hitTop)
        #expect(session.ownAnnotations.isEmpty)

        let storedOwn = try await persistence.fetchInkAnnotation(id: ownRec.id)
        #expect(storedOwn?.deleted == true)
        let outbox = try await persistence.fetchPendingInkOutboxOps()
        #expect(outbox.last?.action == .delete)
        #expect(session.teammateAnnotations == [teammateRecord])
    }

    // MARK: - Draw Mode Gesture Gating

    @Test("Draw mode gates off page turns, swipes, text selection, links, and overlay dismiss; exiting restores them")
    @MainActor
    func drawModeGestureGating() {
        #expect(!InkDrawModeGestureGate.allowsPageTurnTap(isDrawModeActive: true))
        #expect(!InkDrawModeGestureGate.allowsPageTurnSwipe(isDrawModeActive: true))
        #expect(!InkDrawModeGestureGate.allowsTextSelection(isDrawModeActive: true))
        #expect(!InkDrawModeGestureGate.allowsLinkTap(isDrawModeActive: true))
        #expect(!InkDrawModeGestureGate.allowsChromeToggle(isDrawModeActive: true))
        #expect(!InkDrawModeGestureGate.allowsOverlayDismiss(isDrawModeActive: true, isChromeVisible: true))

        // Exiting draw mode restores normal reader interaction and 0022 overlay dismiss.
        #expect(InkDrawModeGestureGate.allowsPageTurnTap(isDrawModeActive: false))
        #expect(InkDrawModeGestureGate.allowsPageTurnSwipe(isDrawModeActive: false))
        #expect(InkDrawModeGestureGate.allowsTextSelection(isDrawModeActive: false))
        #expect(InkDrawModeGestureGate.allowsLinkTap(isDrawModeActive: false))
        #expect(InkDrawModeGestureGate.allowsChromeToggle(isDrawModeActive: false))
        #expect(InkDrawModeGestureGate.allowsOverlayDismiss(isDrawModeActive: false, isChromeVisible: true))

        // Verify ReadiumReaderCoordinator honours `setDrawModeActive` on its pan recognizer.
        let coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "epub:abc:123",
            readerToken: UUID(),
            highlightAdapter: ReadiumDecorationHighlightAdapter()
        )
        let dummyPan = UIPanGestureRecognizer()
        coordinator.pageTurnPan = dummyPan

        coordinator.setDrawModeActive(true)
        #expect(coordinator.isDrawModeActive)
        #expect(dummyPan.isEnabled == false)
        #expect(coordinator.gestureRecognizerShouldBegin(dummyPan) == false)

        coordinator.setDrawModeActive(false)
        #expect(!coordinator.isDrawModeActive)
        #expect(dummyPan.isEnabled == true)
    }
}
