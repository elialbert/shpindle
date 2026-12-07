// Purpose: Unit tests for `InkDrawingSession` (session record batching, 4000-point
// rollover, color switching, undo rewrite/tombstone, reflow-aware eraser that never
// erases teammate ink) and draw-mode gesture gating (task 0023).

import Foundation
import CoreGraphics
import SwiftData
import Testing
import UIKit
@testable import vreader

/// Controllable suspending `InkPersisting` stub used to test actor reentrancy
/// and persistence ordering without relying on `Task.sleep` (findings #1 and #7).
private actor SuspendingInkStore: InkPersisting {
    enum Event: Equatable, Sendable {
        case upsertStart(UUID)
        case upsertEnd(UUID)
        case deleteStart(UUID)
        case deleteEnd(UUID)
    }

    private(set) var events: [Event] = []
    private var activeCallCount = 0
    private(set) var maxConcurrentCalls = 0
    private var pauseNextCall = false
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func armPauseOnNextPersistenceCall() {
        pauseNextCall = true
    }

    func waitUntilPausedCallEntered() async {
        if releaseContinuation != nil { return }
        await withCheckedContinuation { cont in
            enteredContinuation = cont
        }
    }

    func releasePausedCall() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    private func suspendIfArmed() async {
        guard pauseNextCall else { return }
        pauseNextCall = false
        await withCheckedContinuation { cont in
            releaseContinuation = cont
            enteredContinuation?.resume()
            enteredContinuation = nil
        }
    }

    func saveLocalInkUpsert(_ record: InkAnnotationRecord) async throws -> InkOutboxOpRecord {
        activeCallCount += 1
        maxConcurrentCalls = max(maxConcurrentCalls, activeCallCount)
        events.append(.upsertStart(record.id))
        await suspendIfArmed()
        events.append(.upsertEnd(record.id))
        activeCallCount -= 1
        return InkOutboxOpRecord(
            opId: UUID(), annotationId: record.id, bookId: record.bookId,
            bookFingerprintKey: record.bookFingerprintKey, fileSha256: record.fileSha256,
            action: .upsert, baseRev: record.rev, payload: nil, createdAt: Date(), sequence: 1
        )
    }

    func saveLocalInkDelete(
        annotationId: UUID, bookFingerprintKey: String, bookId: String?, fileSha256: String?
    ) async throws -> InkOutboxOpRecord? {
        activeCallCount += 1
        maxConcurrentCalls = max(maxConcurrentCalls, activeCallCount)
        events.append(.deleteStart(annotationId))
        await suspendIfArmed()
        events.append(.deleteEnd(annotationId))
        activeCallCount -= 1
        return InkOutboxOpRecord(
            opId: UUID(), annotationId: annotationId, bookId: bookId,
            bookFingerprintKey: bookFingerprintKey, fileSha256: fileSha256,
            action: .delete, baseRev: 0, payload: nil, createdAt: Date(), sequence: 1
        )
    }

    func fetchLiveInkAnnotations(bookFingerprintKey: String, bookId: String?, fileSha256: String?) async throws -> [InkAnnotationRecord] { [] }
    func fetchAllInkAnnotations(includeDeleted: Bool) async throws -> [InkAnnotationRecord] { [] }
    func fetchInkAnnotation(id: UUID) async throws -> InkAnnotationRecord? { nil }
    func fetchTeammateInkAnnotations(bookFingerprintKey: String?, bookId: String?, fileSha256: String?) async throws -> [TeammateInkAnnotationRecord] { [] }
    func fetchAllTeammateInkAnnotations() async throws -> [TeammateInkAnnotationRecord] { [] }
    func fetchPendingInkOutboxOps() async throws -> [InkOutboxOpRecord] { [] }
    func fetchInkSyncState() async throws -> InkSyncCursorState {
        InkSyncCursorState(syncCursor: nil, syncEpoch: nil, tenantId: nil, teamCursor: nil, headRev: 0, teamHeadRev: 0)
    }
    func fetchSyncedBooks() async throws -> [ShpindexBookRecord] { [] }
    func upsertSyncedBooks(_ books: [ShpindexBookRecord]) async throws {}
    func applyPushApplied(opId: UUID, annotationId: UUID, newRev: Int64, resolvedBookId: String?) async throws {}
    func applyPushAdoptEntity(opId: UUID, entity: InkAnnotationRecord) async throws {}
    func applyPushGone(opId: UUID, annotationId: UUID) async throws {}
    func clearRejectedOutboxOp(opId: UUID) async throws {}
    func applyIncrementalSyncPull(_ batch: InkPullChangeBatch) async throws {}
    func applyIncrementalTeamPull(_ batch: TeamInkChangeBatch) async throws {}
    func replaceTeammateInkSnapshot(records: [TeammateInkAnnotationRecord], cursor: String, headRev: Int64) async throws {}
    func applyPrunedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyTenantChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
    func applyTenantAndEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {}
}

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

    @Test("Undo rewrites record when strokes remain and tombstones/deletes when last stroke removed", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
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

    @Test("Eraser hits accurately on rotated/reflowed viewport, rewrites then deletes, never erases teammate ink", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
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

    // MARK: - Review Finding Regressions (#1, #7, #10)

    @Test("Finding #1: concurrent erase calls never trap across awaits and serialize persistence")
    @MainActor
    func concurrentEraseDoesNotCrashAndSerializesPersistence() async throws {
        let store = SuspendingInkStore()
        let session = InkDrawingSession(store: store)
        session.beginDrawModeSession()

        let anchor = try sampleAnchor()
        let layout = try InkLayout(aspectRatio: 1.0, fontSize: 18.0)
        let box = CGSize(width: 200, height: 200)

        // Create two separate records (via color switch) at y=5000 (100px) and y=2000 (40px).
        let s1 = try InkStroke(flatCoordinates: [0, 5000, 10_000, 5000])
        let r1 = try await session.commitStroke(
            s1, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        session.selectColor(.green)
        let s2 = try InkStroke(flatCoordinates: [0, 2000, 10_000, 2000])
        let r2 = try await session.commitStroke(
            s2, pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        let snapshotVisible = session.ownAnnotations
        #expect(snapshotVisible.count == 2)

        // Arm a suspension on the first erase's persistence write, then launch a
        // second overlapping erase before the first completes.
        await store.armPauseOnNextPersistenceCall()
        let erase1 = Task { @MainActor in
            try await session.erase(
                segmentFrom: CGPoint(x: 100, y: 35),
                to: CGPoint(x: 100, y: 105),
                contentBoxSize: box,
                visibleOwnRecords: snapshotVisible,
                extraTolerancePx: 4.0
            )
        }
        await store.waitUntilPausedCallEntered()

        // While erase1 is suspended inside persistence, erase2 arrives with the stale
        // visible snapshot — must not trap on out-of-bounds indices or double-delete!
        let erase2 = Task { @MainActor in
            try await session.erase(
                segmentFrom: CGPoint(x: 100, y: 35),
                to: CGPoint(x: 100, y: 105),
                contentBoxSize: box,
                visibleOwnRecords: snapshotVisible,
                extraTolerancePx: 4.0
            )
        }
        await store.releasePausedCall()

        let hit1 = try await erase1.value
        let hit2 = try await erase2.value
        #expect(hit1)
        #expect(!hit2)
        #expect(session.ownAnnotations.isEmpty)

        // Persistence calls must have been strictly serialized (max concurrency == 1),
        // and each record deleted exactly once.
        #expect(await store.maxConcurrentCalls == 1)
        let deleteStarts = await store.events.compactMap { event -> UUID? in
            if case .deleteStart(let id) = event { return id }
            return nil
        }
        #expect(Set(deleteStarts) == Set([r1.id, r2.id]))
        #expect(deleteStarts.count == 2)
    }

    @Test("Finding #7: finishing one stroke captures & clears before first await so next stroke is preserved")
    @MainActor
    func finishStrokeClearsBeforeAwaitPreservingNextStroke() async throws {
        let store = SuspendingInkStore()
        let session = InkDrawingSession(store: store)
        session.beginDrawModeSession()

        let anchor = try sampleAnchor()
        let layout = try InkLayout(aspectRatio: 1.0, fontSize: 18.0)
        let box = CGSize(width: 200, height: 200)

        // Draw stroke 1.
        session.beginStroke(at: CGPoint(x: 20, y: 20), contentBoxSize: box)
        session.continueStroke(to: CGPoint(x: 100, y: 20), contentBoxSize: box)

        await store.armPauseOnNextPersistenceCall()
        let finishFirst = Task { @MainActor in
            try await session.finishStroke(
                pageAnchor: anchor, layout: layout,
                bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
            )
        }
        await store.waitUntilPausedCallEntered()

        // inProgressPoints MUST already be cleared before persistence finishes!
        #expect(session.inProgressPoints.isEmpty)

        // Start stroke 2 while stroke 1 is still awaiting persistence.
        session.beginStroke(at: CGPoint(x: 40, y: 160), contentBoxSize: box)
        session.continueStroke(to: CGPoint(x: 160, y: 160), contentBoxSize: box)
        let expectedSecondPoints = session.inProgressPoints
        #expect(expectedSecondPoints.count == 2)

        // Complete stroke 1's persistence — stroke 2's inProgressPoints must remain intact!
        await store.releasePausedCall()
        let firstRecord = try await finishFirst.value
        #expect(firstRecord?.strokes.count == 1)
        #expect(session.inProgressPoints == expectedSecondPoints)

        // Now finish stroke 2 and confirm both strokes are saved cleanly and distinctly.
        let secondRecord = try await session.finishStroke(
            pageAnchor: anchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        #expect(secondRecord?.strokes.count == 2)
        #expect(session.inProgressPoints.isEmpty)
        #expect(secondRecord?.strokes[0].points.first?.y == 1000) // 20/200 * 10000
        #expect(secondRecord?.strokes[1].points.first?.y == 8000) // 160/200 * 10000
    }

    @Test("Finding #10: unanchored missing-href ink is surfaced in toolbar banner and deletable without touching teammate ink", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
    @MainActor
    func unanchoredMissingHrefFallbackAndDeletion() async throws {
        let persistence = try makePersistence()
        let session = InkDrawingSession(store: persistence)
        session.beginDrawModeSession()

        let missingAnchor = try InkAnchorBuilder.makeAnchor(href: "OEBPS/removed-chapter.xhtml", progression: 0.4)
        let validAnchor = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.1)
        let layout = try InkLayout(aspectRatio: 0.65, fontSize: 18.0)

        let unanchored = try await session.commitStroke(
            try InkStroke(flatCoordinates: [1000, 1000, 2000, 1000]),
            pageAnchor: missingAnchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        let anchored = try await session.commitStroke(
            try InkStroke(flatCoordinates: [3000, 3000, 4000, 3000]),
            pageAnchor: validAnchor, layout: layout,
            bookId: "book-1", bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa"
        )
        let teammate = TeammateInkAnnotationRecord(
            userId: "mate-1", annotationId: UUID(), bookId: "book-1",
            bookFingerprintKey: "epub:aaa:100", fileSha256: "aaa",
            locator: missingAnchor, color: "blue", opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [500, 500, 900, 500])],
            layout: layout, rev: 10, clientCreatedAt: nil, createdAt: nil, updatedAt: nil
        )
        session.teammateAnnotations = [teammate]

        let pages = ["OEBPS/ch1.xhtml": InkChapterPageSlice.uniformSlices(pageCount: 2)]
        let before = session.visibleInk(
            currentHref: "OEBPS/ch1.xhtml",
            currentPageIndex: 0,
            availableHrefs: ["OEBPS/ch1.xhtml"],
            pagesByHref: pages
        )
        #expect(before.own.map(\.id) == [anchored.id])
        #expect(before.unanchoredOwn.map(\.id) == [unanchored.id])

        // Verify toolbar banner copy for 0, 1, and multiple unanchored drawings.
        #expect(InkDrawToolbarView.unanchoredBannerLabel(count: 0) == nil)
        #expect(InkDrawToolbarView.unanchoredBannerLabel(count: 1) == "1 drawing on missing page")
        #expect(InkDrawToolbarView.unanchoredBannerLabel(count: 3) == "3 drawings on missing pages")

        // Delete the unanchored drawing through the session fallback action.
        let deleted = try await session.deleteOwnAnnotation(id: unanchored.id)
        #expect(deleted)
        #expect((try await session.deleteOwnAnnotation(id: unanchored.id)) == false)

        let after = session.visibleInk(
            currentHref: "OEBPS/ch1.xhtml",
            currentPageIndex: 0,
            availableHrefs: ["OEBPS/ch1.xhtml"],
            pagesByHref: pages
        )
        #expect(after.unanchoredOwn.isEmpty)
        #expect(after.own.map(\.id) == [anchored.id])
        #expect(session.teammateAnnotations == [teammate])

        let stored = try await persistence.fetchInkAnnotation(id: unanchored.id)
        #expect(stored?.deleted == true)
        let outbox = try await persistence.fetchPendingInkOutboxOps()
        #expect(outbox.last?.action == .delete)
        #expect(outbox.last?.annotationId == unanchored.id)
    }
}
