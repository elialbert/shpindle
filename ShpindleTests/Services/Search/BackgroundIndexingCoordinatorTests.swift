// Purpose: Tests for BackgroundIndexingCoordinator — enqueue, cancel,
// status tracking, serial execution, edge cases.
//
// Coordinators run at the app's `.background` default: `waitUntilIdle()`
// drains the queue itself when the scheduled drain has not started, so a
// starved low-priority task cannot hold a test up (task 0109). Only the
// bug #187 test, which drops the coordinator, waits on the scheduled drain.

import Testing
import Foundation
@testable import Shpindle

// MARK: - Mock Search Service

/// Mock SearchProviding for testing indexing coordination.
actor MockSearchService: SearchProviding {
    private(set) var indexCallCount = 0
    private(set) var indexedKeys: [String] = []
    private(set) var removedKeys: [String] = []
    private var indexed: Set<String> = []
    var shouldThrow = false
    private var isHeld = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var callWaiters: [CheckedContinuation<Void, Never>] = []

    func indexBook(
        fingerprint: DocumentFingerprint,
        textUnits: [TextUnit],
        segmentBaseOffsets: [Int: Int]?
    ) async throws {
        if isHeld {
            await withCheckedContinuation { held.append($0) }
        }
        if shouldThrow {
            throw SearchServiceTestError.indexFailed
        }
        indexCallCount += 1
        indexedKeys.append(fingerprint.canonicalKey)
        indexed.insert(fingerprint.canonicalKey)
        callWaiters.forEach { $0.resume() }
        callWaiters = []
    }

    func search(
        query: String,
        bookFingerprint: DocumentFingerprint,
        page: Int,
        pageSize: Int
    ) async throws -> SearchResultPage {
        SearchResultPage(results: [], page: page, hasMore: false, totalEstimate: 0)
    }

    func removeIndex(fingerprint: DocumentFingerprint) async throws {
        removedKeys.append(fingerprint.canonicalKey)
        indexed.remove(fingerprint.canonicalKey)
    }

    func isIndexed(fingerprint: DocumentFingerprint) async -> Bool {
        indexed.contains(fingerprint.canonicalKey)
    }
}

enum SearchServiceTestError: Error {
    case indexFailed
}

@Suite("BackgroundIndexingCoordinator", .timeLimit(.minutes(1)))
struct BackgroundIndexingCoordinatorTests {

    // MARK: - Helpers

    private static let fp1 = DocumentFingerprint(
        contentSHA256: "aabbccdd00112233aabbccdd00112233aabbccdd00112233aabbccdd00112233",
        fileByteCount: 1024,
        format: .txt
    )

    private static let fp2 = DocumentFingerprint(
        contentSHA256: "bbccddee00112233bbccddee00112233bbccddee00112233bbccddee00112233",
        fileByteCount: 2048,
        format: .pdf
    )

    // MARK: - Enqueue

    @Test func enqueueIndexingSetsStatusToIndexing() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let units = [TextUnit(sourceUnitId: "txt:segment:0", text: "Hello")]
        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1,
            textUnits: units,
            segmentBaseOffsets: nil
        )

        await coordinator.waitUntilIdle()

        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        #expect(status == .indexed)
    }

    @Test func enqueueCallsSearchService() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let units = [TextUnit(sourceUnitId: "txt:segment:0", text: "Hello")]
        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1,
            textUnits: units,
            segmentBaseOffsets: nil
        )

        await coordinator.waitUntilIdle()

        let count = await mock.indexCallCount
        #expect(count == 1)
    }

    // MARK: - Cancel

    @Test func cancelChangesStatusToNotIndexed() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        // Cancel before enqueue — should be no-op
        await coordinator.cancelIndexing(fingerprint: Self.fp1)
        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        #expect(status == .notIndexed)
    }

    // MARK: - Status Tracking

    @Test func statusNotIndexedByDefault() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        #expect(status == .notIndexed)
    }

    @Test func statusIndexedAfterSuccess() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let units = [TextUnit(sourceUnitId: "txt:segment:0", text: "Test")]
        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1,
            textUnits: units,
            segmentBaseOffsets: nil
        )

        await coordinator.waitUntilIdle()

        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        #expect(status == .indexed)
    }

    @Test func statusFailedAfterError() async {
        let mock = MockSearchService()
        await mock.setThrow(true)
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let units = [TextUnit(sourceUnitId: "txt:segment:0", text: "Test")]
        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1,
            textUnits: units,
            segmentBaseOffsets: nil
        )

        await coordinator.waitUntilIdle()

        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        if case .failed = status {
            // Expected
        } else {
            Issue.record("Expected .failed status, got \(status)")
        }
    }

    // MARK: - Multiple Books

    @Test func multipleBooksSerialized() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let units1 = [TextUnit(sourceUnitId: "txt:segment:0", text: "Book one")]
        let units2 = [TextUnit(sourceUnitId: "pdf:page:0", text: "Book two")]

        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1,
            textUnits: units1,
            segmentBaseOffsets: nil
        )
        await coordinator.enqueueIndexing(
            fingerprint: Self.fp2,
            textUnits: units2,
            segmentBaseOffsets: nil
        )

        await coordinator.waitUntilIdle()

        let count = await mock.indexCallCount
        #expect(count == 2)

        let status1 = await coordinator.indexingStatus(fingerprint: Self.fp1)
        let status2 = await coordinator.indexingStatus(fingerprint: Self.fp2)
        #expect(status1 == .indexed)
        #expect(status2 == .indexed)
    }

    // MARK: - parseFingerprintKey

    @Test func parseFingerprintKeyValid() {
        let fp = BackgroundIndexingCoordinator.parseFingerprintKey(
            "txt:aabbccdd00112233aabbccdd00112233aabbccdd00112233aabbccdd00112233:1024"
        )
        #expect(fp != nil)
        #expect(fp?.format == .txt)
        #expect(fp?.fileByteCount == 1024)
    }

    @Test func parseFingerprintKeyInvalidFormat() {
        let fp = BackgroundIndexingCoordinator.parseFingerprintKey("invalid:abc:1024")
        #expect(fp == nil)
    }

    @Test func parseFingerprintKeyMissingParts() {
        let fp = BackgroundIndexingCoordinator.parseFingerprintKey("txt:abc")
        #expect(fp == nil)
    }

    @Test func parseFingerprintKeyInvalidByteCount() {
        let fp = BackgroundIndexingCoordinator.parseFingerprintKey(
            "txt:aabbccdd00112233aabbccdd00112233aabbccdd00112233aabbccdd00112233:notanumber"
        )
        #expect(fp == nil)
    }

    // MARK: - Deduplication

    @Test func enqueueDeduplicatesSameFingerprint() async {
        let mock = MockSearchService()
        await mock.hold()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        let units1 = [TextUnit(sourceUnitId: "txt:segment:0", text: "Version 1")]
        let units2 = [TextUnit(sourceUnitId: "txt:segment:0", text: "Version 2")]

        // Another book occupies the serial queue, so both fp1 jobs are pending.
        await coordinator.enqueueIndexing(fingerprint: Self.fp2, textUnits: units1, segmentBaseOffsets: nil)
        await coordinator.enqueueIndexing(fingerprint: Self.fp1, textUnits: units1, segmentBaseOffsets: nil)
        await coordinator.enqueueIndexing(fingerprint: Self.fp1, textUnits: units2, segmentBaseOffsets: nil)
        await mock.release()
        await coordinator.waitUntilIdle()

        // Should only index once (deduped), not twice
        let keys = await mock.indexedKeys
        #expect(keys == [Self.fp2.canonicalKey, Self.fp1.canonicalKey])
        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        #expect(status == .indexed)
    }

    // MARK: - Empty Text Units

    @Test func enqueueEmptyTextUnits() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock)

        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1,
            textUnits: [],
            segmentBaseOffsets: nil
        )

        await coordinator.waitUntilIdle()

        let status = await coordinator.indexingStatus(fingerprint: Self.fp1)
        #expect(status == .indexed) // Empty units should still succeed
    }

    // MARK: - Task 0109: a drain that is never scheduled

    /// A scheduled drain that never starts, as a starved `.background` task.
    private static let neverRuns: BackgroundIndexingCoordinator.DrainScheduler = { _, _ in }

    @Test func waitUntilIdleDrainsWhenTheScheduledDrainNeverStarts() async {
        let mock = MockSearchService()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock, scheduleDrain: Self.neverRuns)

        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1, textUnits: [TextUnit(sourceUnitId: "txt:segment:0", text: "A")],
            segmentBaseOffsets: nil)
        await coordinator.enqueueIndexing(
            fingerprint: Self.fp2, textUnits: [TextUnit(sourceUnitId: "pdf:page:0", text: "B")],
            segmentBaseOffsets: nil)
        await coordinator.waitUntilIdle()

        #expect(await mock.indexedKeys == [Self.fp1.canonicalKey, Self.fp2.canonicalKey])
        #expect(await coordinator.indexingStatus(fingerprint: Self.fp2) == .indexed)
    }

    /// The scheduled drain and a waiter never both run the queue.
    @Test func scheduledDrainAndWaiterDrainOnce() async {
        let mock = MockSearchService()
        await mock.hold()
        let started = AsyncStream<Void>.makeStream()
        let coordinator = BackgroundIndexingCoordinator(searchService: mock, scheduleDrain: { _, drain in
            Task { started.continuation.yield(); await drain() }
        })

        await coordinator.enqueueIndexing(
            fingerprint: Self.fp1, textUnits: [TextUnit(sourceUnitId: "txt:segment:0", text: "A")],
            segmentBaseOffsets: nil)
        var events = started.stream.makeAsyncIterator()
        _ = await events.next()
        async let idle: Void = coordinator.waitUntilIdle()
        await mock.release()
        await idle

        #expect(await mock.indexCallCount == 1)
    }

    // MARK: - Bug #187 (GH #653) — actor retention through detached task

    /// Reproduces bug #187: prior to the fix, `enqueueIndexing` scheduled
    /// its `processQueue()` work via `Task.detached(priority: .background)
    /// { [weak self] in ... }`. If the caller's strong reference to the
    /// coordinator went out of scope before the detached task started
    /// running, `self` would be nil and `processQueue` never ran —
    /// indexing silently failed. This is exactly what happened in
    /// `ReaderSearchCoordinator.setup`, which created the coordinator as
    /// a local, awaited `enqueueIndexing`, then returned (dropping the
    /// local). Symptom: EPUB search returns "No Results" because the
    /// FTS5 store was never written.
    ///
    /// Fix: capture `self` strongly in the detached task so the actor
    /// stays alive until processing drains. Verified here by creating
    /// the coordinator inside an `async let` block, awaiting it, then
    /// dropping the strong reference. The mock
    /// must then be called — proving the actor survived to process
    /// the queue without an external retainer.
    @Test func enqueueIndexing_processesEvenWhenCallerDropsCoordinator() async throws {
        let mock = MockSearchService()
        nonisolated(unsafe) weak var weakCoordinator: BackgroundIndexingCoordinator?

        // Inner scope: create coordinator, enqueue, then exit scope so
        // the local strong reference goes out of scope.
        do {
            // The only wait here is on the scheduled drain itself.
            let coordinator = BackgroundIndexingCoordinator(searchService: mock, priority: .medium)
            weakCoordinator = coordinator
            let units = [TextUnit(sourceUnitId: "txt:segment:0", text: "Hello")]
            await coordinator.enqueueIndexing(
                fingerprint: Self.fp1,
                textUnits: units,
                segmentBaseOffsets: nil
            )
        } // `coordinator` strong reference released here

        await mock.waitForIndexCall()

        // The mock should have been called even though the caller's
        // strong reference was dropped. If `processQueue` was scheduled
        // with `[weak self]` (pre-fix), `self` would be nil at task
        // start and `indexBook` would never run.
        let callCount = await mock.indexCallCount
        #expect(callCount == 1, "indexBook must run even after the caller drops its strong reference to the coordinator — strong self-capture in the detached task keeps the actor alive while pendingJobs has work.")

        // Sanity: after processing completes and the test drops its
        // weak reference, the actor can be deallocated normally.
        // (Don't assert weakCoordinator == nil here — Swift's actor
        // deallocation timing is not deterministic enough for that
        // assertion to be reliable across CI runs; the load-bearing
        // assertion is the callCount above.)
        _ = weakCoordinator
    }
}

// MARK: - MockSearchService helpers

extension MockSearchService {
    func setThrow(_ value: Bool) {
        shouldThrow = value
    }

    /// Makes `indexBook` suspend until `release()`.
    func hold() {
        isHeld = true
    }

    func release() {
        isHeld = false
        held.forEach { $0.resume() }
        held = []
    }

    /// Suspends until at least one `indexBook` call has completed.
    func waitForIndexCall() async {
        guard indexCallCount == 0 else { return }
        await withCheckedContinuation { callWaiters.append($0) }
    }
}
