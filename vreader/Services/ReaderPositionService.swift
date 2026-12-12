// Purpose: Debounced reading position persistence service.
// Encapsulates the save-position debounce pattern shared across all reader VMs.
// Extracted in WI-006 — service-only, no adopters until WI-008a–d.
//
// Key decisions:
// - @MainActor isolation — one instance per book open, owned by the VM.
// - scheduleSave debounces via Task.sleep; cancel cancels pending task.
// - saveNow is truly async and awaitable (not fire-and-forget).
// - saveNow cancels any pending debounced save to avoid stale overwrites.
// - deinit calls cancel() to prevent leaked tasks.
// - Does NOT construct locators (format-specific, stays in VM).
//
// @coordinates-with ReadingPositionPersisting.swift, PersistenceActor+ReadingPosition.swift

import Foundation

/// Debounced position save service for reader ViewModels.
@MainActor
final class ReaderPositionService {
    private let bookFingerprintKey: String
    private let deviceId: String
    private let persistence: any ReadingPositionPersisting
    private let debounceNanoseconds: UInt64
    private let sleep: DebounceSleep

    private var debounceTask: Task<Void, Never>?
    #if DEBUG
    /// The pending debounced save, for tests to await its completion.
    var debounceTaskForTests: Task<Void, Never>? { debounceTask }
    #endif
    /// Monotonic version counter to prevent stale debounced writes from overwriting saveNow.
    private var saveVersion: UInt64 = 0
    /// Task 0165: writes wait for this (the open's read of the saved place),
    /// so the open never reads this reader's own write as the saved place.
    private var writeBarrier: Task<Void, Never>?
    /// Task 0165: the last `saveNow` write; held writes land in call order.
    private var lastNowWrite: Task<Void, Never>?

    init(
        bookFingerprintKey: String,
        deviceId: String,
        persistence: any ReadingPositionPersisting,
        debounceNanoseconds: UInt64 = 2_000_000_000,
        sleep: @escaping DebounceSleep = DebounceSleeper.uptime
    ) {
        self.bookFingerprintKey = bookFingerprintKey
        self.deviceId = deviceId
        self.persistence = persistence
        self.debounceNanoseconds = debounceNanoseconds
        self.sleep = sleep
    }

    deinit {
        debounceTask?.cancel()
    }

    // MARK: - Public API

    /// Task 0165: holds every write until `barrier` resolves. Writes made
    /// meanwhile land afterwards, in order; the last one wins.
    func holdWrites(until barrier: Task<Void, Never>) {
        writeBarrier = barrier
        lastNowWrite = nil
        Task { [weak self] in
            await barrier.value
            if self?.writeBarrier == barrier { self?.writeBarrier = nil }
        }
    }

    /// Everything a new write must land after: the barrier, then earlier `saveNow`s.
    private var pendingWrites: Task<Void, Never>? { lastNowWrite ?? writeBarrier }

    /// Schedules a debounced save. Rapid calls coalesce — only the last locator persists.
    func scheduleSave(locator: Locator) {
        saveVersion &+= 1
        let capturedVersion = saveVersion
        debounceTask?.cancel()
        debounceTask = Task { [weak self, bookFingerprintKey, deviceId, persistence, debounceNanoseconds, sleep] in
            do {
                try await sleep(.nanoseconds(clamping: debounceNanoseconds))
                if let pending = self?.pendingWrites { await pending.value }
                // Drop stale write if saveNow or another scheduleSave bumped the version
                guard !Task.isCancelled, self?.saveVersion == capturedVersion else { return }
                try await persistence.savePosition(
                    bookFingerprintKey: bookFingerprintKey,
                    locator: locator,
                    deviceId: deviceId
                )
            } catch is CancellationError {
                // Expected when debounce is reset or cancelled
            } catch {
                // Persistence errors are non-fatal — caller logs if needed
            }
        }
    }

    /// Saves immediately. Awaitable — returns only after persistence completes.
    /// Cancels any pending debounced save and bumps version to prevent stale overwrites.
    func saveNow(locator: Locator) async {
        saveVersion &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        guard let pending = pendingWrites else {
            try? await persistence.savePosition(
                bookFingerprintKey: bookFingerprintKey,
                locator: locator,
                deviceId: deviceId
            )
            return
        }
        let write = Task { [bookFingerprintKey, deviceId, persistence] in
            await pending.value
            try? await persistence.savePosition(
                bookFingerprintKey: bookFingerprintKey, locator: locator, deviceId: deviceId)
        }
        lastNowWrite = write
        Task { [weak self] in
            await write.value
            if self?.lastNowWrite == write { self?.lastNowWrite = nil }
        }
        await write.value
    }

    /// Cancels any pending debounced save. Safe to call multiple times.
    func cancel() {
        debounceTask?.cancel()
        debounceTask = nil
    }
}
