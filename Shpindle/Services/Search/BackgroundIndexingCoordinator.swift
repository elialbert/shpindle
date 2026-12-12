// Purpose: Manages background indexing queue for search.
// Ensures serial execution to avoid concurrent FTS5 index writes.
//
// Key decisions:
// - Protocol `IndexingCoordinating` for testability.
// - Uses actor isolation for thread-safe status tracking.
// - Serial queue via AsyncStream to avoid concurrent index writes.
// - Background priority tasks for non-blocking indexing.
// - Supports enqueue, cancel, and status checking.
// - `waitUntilIdle()` never polls. If the scheduled drain has not started
//   (the system can hold `.background` work back for minutes, and awaiting it
//   does not reliably raise it), the waiter runs the drain itself, at its own
//   priority (task 0109). Either way only one drain runs at a time.
//
// @coordinates-with SearchService.swift, SearchTextExtractor.swift

import Foundation

// MARK: - Status

/// Status of indexing for a specific book.
enum IndexingStatus: Sendable, Equatable {
    case notIndexed
    case indexing
    case indexed
    case failed(String)
}

// MARK: - Protocol

/// Protocol for managing background indexing operations.
protocol IndexingCoordinating: Sendable {
    /// Enqueues a book for background indexing.
    func enqueueIndexing(
        fingerprint: DocumentFingerprint,
        textUnits: [TextUnit],
        segmentBaseOffsets: [Int: Int]?
    ) async

    /// Cancels pending indexing for a book.
    func cancelIndexing(fingerprint: DocumentFingerprint) async

    /// Returns the current indexing status for a book.
    func indexingStatus(fingerprint: DocumentFingerprint) async -> IndexingStatus
}

// MARK: - Implementation

/// Coordinates background indexing with serial execution.
actor BackgroundIndexingCoordinator: IndexingCoordinating {

    private let searchService: any SearchProviding
    private var statuses: [String: IndexingStatus] = [:]
    private var cancelledKeys: Set<String> = []
    private var pendingJobs: [(String, [TextUnit], [Int: Int]?)] = []
    private var isProcessing = false
    /// Which scheduled drain may still claim the queue; bumped per drain.
    private var drainGeneration = 0
    private var isDrainClaimed = true
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private let priority: TaskPriority
    private let scheduleDrain: DrainScheduler

    /// Starts `drain` some time later. Tests pass one that never does, as a
    /// starved low-priority task.
    typealias DrainScheduler = @Sendable (TaskPriority, @escaping @Sendable () async -> Void) -> Void

    init(
        searchService: any SearchProviding, priority: TaskPriority = .background,
        scheduleDrain: @escaping DrainScheduler = { priority, drain in
            Task.detached(priority: priority) { await drain() }
        }
    ) {
        self.searchService = searchService
        self.priority = priority
        self.scheduleDrain = scheduleDrain
    }

    func enqueueIndexing(
        fingerprint: DocumentFingerprint,
        textUnits: [TextUnit],
        segmentBaseOffsets: [Int: Int]?
    ) async {
        let key = fingerprint.canonicalKey
        cancelledKeys.remove(key)
        statuses[key] = .indexing
        // Dedupe: replace existing pending job for same key
        pendingJobs.removeAll { $0.0 == key }
        pendingJobs.append((key, textUnits, segmentBaseOffsets))

        if !isProcessing {
            isProcessing = true
            // Bug #187 (GH #653): strong `self` capture so the actor stays
            // alive until `processQueue()` drains all enqueued jobs. The
            // previous `[weak self]` capture deallocated the actor when
            // the caller's local reference went out of scope (which it
            // does in `ReaderSearchCoordinator.setup`, where the
            // coordinator is created as a local, awaited, then dropped).
            // With weak capture, the detached task could be scheduled
            // BEFORE the caller returns but START running AFTER the
            // actor was deallocated — `self?` becomes nil and
            // `processQueue` never runs, so indexing silently fails.
            // Strong capture is correct here because `pendingJobs` is
            // non-empty (we just appended) — the actor *must* live to
            // drain them. Once `processQueue` returns (queue empty,
            // `isProcessing = false`), the Task's strong reference drops
            // and the actor can be deallocated normally.
            drainGeneration += 1
            isDrainClaimed = false
            let generation = drainGeneration
            scheduleDrain(priority) { await self.drain(generation) }
        }
    }

    func cancelIndexing(fingerprint: DocumentFingerprint) async {
        let key = fingerprint.canonicalKey
        cancelledKeys.insert(key)
        pendingJobs.removeAll { $0.0 == key }
        if statuses[key] == .indexing {
            statuses[key] = .notIndexed
        }
    }

    func indexingStatus(fingerprint: DocumentFingerprint) async -> IndexingStatus {
        statuses[fingerprint.canonicalKey] ?? .notIndexed
    }

    /// Suspends until the queue has drained. Returns at once when idle.
    func waitUntilIdle() async {
        guard isProcessing else { return }
        // Not left to the scheduled drain: it may not have started.
        await drain(drainGeneration)
        if isProcessing {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    // MARK: - Private

    /// Runs the queue unless another drain of this generation got there first.
    private func drain(_ generation: Int) async {
        guard generation == drainGeneration, !isDrainClaimed else { return }
        isDrainClaimed = true
        await processQueue()
    }

    private func processQueue() async {
        while let job = pendingJobs.first {
            pendingJobs.removeFirst()
            let (key, textUnits, offsets) = job

            // Check cancellation before processing
            if cancelledKeys.contains(key) {
                cancelledKeys.remove(key)
                continue
            }

            // Find the fingerprint from the key
            // The key format is "{format}:{sha256}:{byteCount}"
            guard let fingerprint = Self.parseFingerprintKey(key) else {
                statuses[key] = .failed("Invalid fingerprint key")
                continue
            }

            do {
                try await searchService.indexBook(
                    fingerprint: fingerprint,
                    textUnits: textUnits,
                    segmentBaseOffsets: offsets
                )
                // Check cancellation after processing
                if cancelledKeys.contains(key) {
                    cancelledKeys.remove(key)
                    statuses[key] = .notIndexed
                } else {
                    statuses[key] = .indexed
                }
            } catch {
                if !cancelledKeys.contains(key) {
                    statuses[key] = .failed(
                        error is CancellationError
                            ? "Cancelled"
                            : (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    )
                }
            }
        }
        isProcessing = false
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Parses a canonical key back into a DocumentFingerprint.
    /// Key format: "{format}:{sha256}:{byteCount}"
    static func parseFingerprintKey(_ key: String) -> DocumentFingerprint? {
        let parts = key.split(separator: ":", maxSplits: 2)
        guard parts.count == 3,
              let format = BookFormat(rawValue: String(parts[0])),
              let byteCount = Int64(parts[2]) else {
            return nil
        }
        let sha256 = String(parts[1])
        return DocumentFingerprint.validated(
            contentSHA256: sha256,
            fileByteCount: byteCount,
            format: format
        )
    }
}
