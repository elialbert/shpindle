// Purpose: `@MainActor @Observable` drawing session state machine for translucent
// highlighter ink annotations: stroke capture, simplification, one-record-per-session
// management, transparent 4000-point / 64 KiB budget rollover, color switching,
// undo, and reflow-aware eraser (never erasing teammate ink) (task 0023 §2–§3).
//
// @coordinates-with: InkModels.swift, InkGeometry.swift, InkPageResolver.swift,
//   InkRecords.swift, InkOverlayView.swift, InkDrawToolbarView.swift,
//   ReadiumEPUBHost+Ink.swift

import Foundation
import CoreGraphics
import Observation

/// Active drawing tool inside ink draw mode.
enum InkTool: Equatable, Sendable {
    case highlighter
    case eraser
}

/// Pure gesture gate predicate for draw mode (task 0023 §1).
/// Keeps page-turn, text-selection, link-tap, and chrome-toggle gating unit-testable.
enum InkDrawModeGestureGate {
    static func allowsPageTurnTap(isDrawModeActive: Bool) -> Bool { !isDrawModeActive }
    static func allowsPageTurnSwipe(isDrawModeActive: Bool) -> Bool { !isDrawModeActive }
    static func allowsTextSelection(isDrawModeActive: Bool) -> Bool { !isDrawModeActive }
    static func allowsLinkTap(isDrawModeActive: Bool) -> Bool { !isDrawModeActive }
    static func allowsChromeToggle(isDrawModeActive: Bool) -> Bool { !isDrawModeActive }
    static func allowsOverlayDismiss(isDrawModeActive: Bool, isChromeVisible: Bool) -> Bool {
        !isDrawModeActive && isChromeVisible
    }
}

/// Tracks one stroke drawn during the current draw session for Undo.
struct InkUndoEntry: Equatable, Sendable {
    let recordId: UUID
    let stroke: InkStroke
}

/// Main-actor observable state machine managing ink drawing, undo, erasing, and page visibility.
@MainActor
@Observable
final class InkDrawingSession {
    var selectedColor: InkHighlightColor = .yellow
    var tool: InkTool = .highlighter
    var normalizedWidth: Double = InkConstants.defaultNormalizedWidth
    var opacity: Double = InkConstants.defaultOpacity

    /// Live points of the stroke currently under the user's finger (normalized `0...10000`).
    var inProgressPoints: [InkPoint] = []

    /// All live caller-owned ink records for the open book.
    var ownAnnotations: [InkAnnotationRecord] = []
    /// All read-only teammate ink records for the open book.
    var teammateAnnotations: [TeammateInkAnnotationRecord] = []

    /// Active record ID for the current drawing session on the current page.
    /// Cleared on color switch, page change, exit draw mode, or budget rollover.
    private(set) var activeSessionRecordId: UUID?

    /// Strokes drawn in the current draw session (LIFO) for Undo.
    private(set) var undoStack: [InkUndoEntry] = []

    /// Last eraser point during an active drag gesture.
    private var lastEraserPoint: CGPoint?

    private let store: (any InkPersisting)?

    var canUndo: Bool { !undoStack.isEmpty }

    init(store: (any InkPersisting)? = nil) {
        self.store = store
    }

    // MARK: - Load & Lifecycle

    func loadAnnotations(
        bookFingerprintKey: String,
        bookId: String? = nil,
        fileSha256: String? = nil
    ) async throws {
        guard let store else { return }
        ownAnnotations = try await store.fetchLiveInkAnnotations(
            bookFingerprintKey: bookFingerprintKey,
            bookId: bookId,
            fileSha256: fileSha256
        )
        teammateAnnotations = try await store.fetchTeammateInkAnnotations(
            bookFingerprintKey: bookFingerprintKey,
            bookId: bookId,
            fileSha256: fileSha256
        )
    }

    func beginDrawModeSession() {
        inProgressPoints = []
        lastEraserPoint = nil
        activeSessionRecordId = nil
        undoStack = []
        tool = .highlighter
    }

    func endDrawModeSession() {
        inProgressPoints = []
        lastEraserPoint = nil
        activeSessionRecordId = nil
        undoStack = []
        tool = .highlighter
    }

    func notifyPageChanged() {
        inProgressPoints = []
        lastEraserPoint = nil
        activeSessionRecordId = nil
    }

    /// Switches highlighter color, flushing the current session record so the
    /// next stroke transparently starts a new `ink` record (§2).
    func selectColor(_ color: InkHighlightColor) {
        if selectedColor != color {
            activeSessionRecordId = nil
        }
        selectedColor = color
        tool = .highlighter
        inProgressPoints = []
        lastEraserPoint = nil
    }

    func toggleEraser() {
        tool = (tool == .eraser) ? .highlighter : .eraser
        inProgressPoints = []
        lastEraserPoint = nil
    }

    // MARK: - Live Stroke Capture

    func beginStroke(at contentBoxPoint: CGPoint, contentBoxSize: CGSize) {
        guard tool == .highlighter else { return }
        let normalized = InkGeometry.normalize(contentBoxPoint, in: contentBoxSize)
        inProgressPoints = [normalized]
    }

    func continueStroke(to contentBoxPoint: CGPoint, contentBoxSize: CGSize) {
        guard tool == .highlighter else { return }
        let normalized = InkGeometry.normalize(contentBoxPoint, in: contentBoxSize)
        if inProgressPoints.last != normalized {
            inProgressPoints.append(normalized)
        }
    }

    /// Finalizes the in-progress stroke: simplifies points, appends to the active
    /// session record (or transparently rolls over to a new record when the
    /// 4000-point / 64 KiB budget would be exceeded or color/page/layout changed),
    /// and persists locally + enqueues sync outbox.
    @discardableResult
    func finishStroke(
        pageAnchor: InkLocator,
        layout: InkLayout,
        bookId: String,
        bookFingerprintKey: String,
        fileSha256: String?,
        simplificationEpsilon: Double = 25.0
    ) async throws -> InkAnnotationRecord? {
        defer { inProgressPoints = [] }
        guard tool == .highlighter, !inProgressPoints.isEmpty else { return nil }

        let simplified = InkStrokeSimplifier.simplify(
            inProgressPoints,
            epsilon: simplificationEpsilon,
            maxPoints: InkConstants.maxPointsPerRecord
        )
        let newStroke = try InkStroke(points: simplified)
        return try await commitStroke(
            newStroke,
            pageAnchor: pageAnchor,
            layout: layout,
            bookId: bookId,
            bookFingerprintKey: bookFingerprintKey,
            fileSha256: fileSha256
        )
    }

    /// Commits a pre-constructed `InkStroke` (shared by `finishStroke` and direct unit tests).
    @discardableResult
    func commitStroke(
        _ newStroke: InkStroke,
        pageAnchor: InkLocator,
        layout: InkLayout,
        bookId: String,
        bookFingerprintKey: String,
        fileSha256: String?
    ) async throws -> InkAnnotationRecord {
        let now = Date()

        // Try appending to the current active session record if compatible and within budgets.
        if let activeId = activeSessionRecordId,
           let idx = ownAnnotations.firstIndex(where: { $0.id == activeId }) {
            let existing = ownAnnotations[idx]
            let sameSessionContext =
                existing.color == selectedColor.rawValue &&
                existing.opacity == opacity &&
                existing.width == normalizedWidth &&
                existing.locator == pageAnchor &&
                existing.layout == layout
            if sameSessionContext {
                let candidateStrokes = existing.strokes + [newStroke]
                if Self.fitsWithinBudget(candidateStrokes) {
                    let updated = InkAnnotationRecord(
                        id: existing.id,
                        bookId: existing.bookId,
                        bookFingerprintKey: existing.bookFingerprintKey,
                        fileSha256: existing.fileSha256 ?? fileSha256,
                        locator: existing.locator,
                        color: existing.color,
                        opacity: existing.opacity,
                        width: existing.width,
                        strokes: candidateStrokes,
                        layout: existing.layout,
                        clientData: existing.clientData,
                        rev: existing.rev,
                        deleted: false,
                        clientCreatedAt: existing.clientCreatedAt,
                        createdAt: existing.createdAt,
                        updatedAt: now
                    )
                    ownAnnotations[idx] = updated
                    undoStack.append(InkUndoEntry(recordId: updated.id, stroke: newStroke))
                    if let store {
                        _ = try await store.saveLocalInkUpsert(updated)
                    }
                    return updated
                }
            }
            // Budget exceeded or context changed → flush active record and roll over.
            activeSessionRecordId = nil
        }

        // Start a new ink record on this page.
        _ = try InkPayloadValidator.validateStrokes([newStroke])
        let newRecord = InkAnnotationRecord(
            id: UUID(),
            bookId: bookId,
            bookFingerprintKey: bookFingerprintKey,
            fileSha256: fileSha256,
            locator: pageAnchor,
            color: selectedColor.rawValue,
            opacity: opacity,
            width: normalizedWidth,
            strokes: [newStroke],
            layout: layout,
            clientData: nil,
            rev: 0,
            deleted: false,
            clientCreatedAt: now,
            createdAt: now,
            updatedAt: now
        )
        ownAnnotations.append(newRecord)
        activeSessionRecordId = newRecord.id
        undoStack.append(InkUndoEntry(recordId: newRecord.id, stroke: newStroke))
        if let store {
            _ = try await store.saveLocalInkUpsert(newRecord)
        }
        return newRecord
    }

    // MARK: - Undo (§3)

    /// Removes the last drawn stroke in the current draw session, rewriting the
    /// `ink` record when strokes remain or deleting/tombstoning it if it was the
    /// only remaining stroke.
    @discardableResult
    func undoLastStroke() async throws -> Bool {
        while let entry = undoStack.popLast() {
            guard let idx = ownAnnotations.firstIndex(where: { $0.id == entry.recordId }) else {
                continue
            }
            let record = ownAnnotations[idx]
            guard let strokeIdx = record.strokes.lastIndex(of: entry.stroke) else {
                continue
            }
            var remaining = record.strokes
            remaining.remove(at: strokeIdx)

            if remaining.isEmpty {
                ownAnnotations.remove(at: idx)
                if activeSessionRecordId == record.id {
                    activeSessionRecordId = nil
                }
                if let store {
                    _ = try await store.saveLocalInkDelete(
                        annotationId: record.id,
                        bookFingerprintKey: record.bookFingerprintKey,
                        bookId: record.bookId,
                        fileSha256: record.fileSha256
                    )
                }
            } else {
                let updated = InkAnnotationRecord(
                    id: record.id,
                    bookId: record.bookId,
                    bookFingerprintKey: record.bookFingerprintKey,
                    fileSha256: record.fileSha256,
                    locator: record.locator,
                    color: record.color,
                    opacity: record.opacity,
                    width: record.width,
                    strokes: remaining,
                    layout: record.layout,
                    clientData: record.clientData,
                    rev: record.rev,
                    deleted: false,
                    clientCreatedAt: record.clientCreatedAt,
                    createdAt: record.createdAt,
                    updatedAt: Date()
                )
                ownAnnotations[idx] = updated
                if let store {
                    _ = try await store.saveLocalInkUpsert(updated)
                }
            }
            return true
        }
        return false
    }

    // MARK: - Eraser (§3, §6)

    func beginErasing(
        at point: CGPoint,
        contentBoxSize: CGSize,
        visibleOwnRecords: [InkAnnotationRecord]
    ) async throws -> Bool {
        lastEraserPoint = point
        return try await erase(
            segmentFrom: point,
            to: point,
            contentBoxSize: contentBoxSize,
            visibleOwnRecords: visibleOwnRecords
        )
    }

    func continueErasing(
        to point: CGPoint,
        contentBoxSize: CGSize,
        visibleOwnRecords: [InkAnnotationRecord]
    ) async throws -> Bool {
        let start = lastEraserPoint ?? point
        lastEraserPoint = point
        return try await erase(
            segmentFrom: start,
            to: point,
            contentBoxSize: contentBoxSize,
            visibleOwnRecords: visibleOwnRecords
        )
    }

    func finishErasing() {
        lastEraserPoint = nil
    }

    /// Evaluates eraser hit-testing in rendered content-box space under the §6
    /// reflow transform against ONLY the caller's own records (never teammate ink).
    /// Rewrites affected records when strokes remain; tombstones/deletes when empty.
    @discardableResult
    func erase(
        segmentFrom a: CGPoint,
        to b: CGPoint,
        contentBoxSize: CGSize,
        visibleOwnRecords: [InkAnnotationRecord],
        extraTolerancePx: Double = InkEraserHitTester.defaultTouchPaddingPx
    ) async throws -> Bool {
        let visibleIds = Set(visibleOwnRecords.map(\.id))
        var erasedAny = false
        let now = Date()

        // Iterate backward so removals don't shift unvisited indices.
        for idx in stride(from: ownAnnotations.count - 1, through: 0, by: -1) {
            let record = ownAnnotations[idx]
            guard visibleIds.contains(record.id) else { continue }

            let transform = InkReflowTransform(
                layout: record.layout,
                contentBoxSize: contentBoxSize,
                normalizedWidth: record.width
            )
            let hitIndices = InkEraserHitTester.hitStrokeIndices(
                in: record.strokes,
                segmentFrom: a,
                to: b,
                transform: transform,
                extraTolerancePx: extraTolerancePx
            )
            guard !hitIndices.isEmpty else { continue }
            erasedAny = true

            var remaining: [InkStroke] = []
            var removedStrokes: [InkStroke] = []
            for (sIdx, stroke) in record.strokes.enumerated() {
                if hitIndices.contains(sIdx) {
                    removedStrokes.append(stroke)
                } else {
                    remaining.append(stroke)
                }
            }

            // Prune erased strokes from the undo stack.
            for removed in removedStrokes {
                if let uIdx = undoStack.lastIndex(where: { $0.recordId == record.id && $0.stroke == removed }) {
                    undoStack.remove(at: uIdx)
                }
            }

            if remaining.isEmpty {
                ownAnnotations.remove(at: idx)
                if activeSessionRecordId == record.id {
                    activeSessionRecordId = nil
                }
                if let store {
                    _ = try await store.saveLocalInkDelete(
                        annotationId: record.id,
                        bookFingerprintKey: record.bookFingerprintKey,
                        bookId: record.bookId,
                        fileSha256: record.fileSha256
                    )
                }
            } else {
                let updated = InkAnnotationRecord(
                    id: record.id,
                    bookId: record.bookId,
                    bookFingerprintKey: record.bookFingerprintKey,
                    fileSha256: record.fileSha256,
                    locator: record.locator,
                    color: record.color,
                    opacity: record.opacity,
                    width: record.width,
                    strokes: remaining,
                    layout: record.layout,
                    clientData: record.clientData,
                    rev: record.rev,
                    deleted: false,
                    clientCreatedAt: record.clientCreatedAt,
                    createdAt: record.createdAt,
                    updatedAt: now
                )
                ownAnnotations[idx] = updated
                if let store {
                    _ = try await store.saveLocalInkUpsert(updated)
                }
            }
        }

        return erasedAny
    }

    // MARK: - Page Partitioning (§6)

    func visibleInk(
        currentHref: String,
        currentPageIndex: Int,
        availableHrefs: [String],
        pagesByHref: [String: [InkChapterPageSlice]]
    ) -> (
        own: [InkAnnotationRecord],
        teammate: [TeammateInkAnnotationRecord],
        unanchoredOwn: [InkAnnotationRecord]
    ) {
        let ownPartition = InkPageResolver.partition(
            items: ownAnnotations,
            locatorOf: \.locator,
            currentHref: currentHref,
            currentPageIndex: currentPageIndex,
            availableHrefs: availableHrefs,
            pagesByHref: pagesByHref
        )
        let teammatePartition = InkPageResolver.partition(
            items: teammateAnnotations,
            locatorOf: \.locator,
            currentHref: currentHref,
            currentPageIndex: currentPageIndex,
            availableHrefs: availableHrefs,
            pagesByHref: pagesByHref
        )
        return (
            own: ownPartition.onCurrentPage,
            teammate: teammatePartition.onCurrentPage,
            unanchoredOwn: ownPartition.unanchoredMissingHref
        )
    }

    // MARK: - Budget Check

    static func fitsWithinBudget(_ strokes: [InkStroke]) -> Bool {
        guard !strokes.isEmpty else { return false }
        let points = InkPayloadValidator.totalPoints(in: strokes)
        guard points <= InkConstants.maxPointsPerRecord else { return false }
        guard let data = try? InkPayloadValidator.compactStrokesJSON(strokes) else { return false }
        return data.count <= InkConstants.maxStrokesJSONBytes
    }
}
