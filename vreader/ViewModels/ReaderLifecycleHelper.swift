import Foundation

/// Saves PDF reading position across page changes and lifecycle events.
@MainActor
final class ReaderLifecycleHelper {
    private let bookFingerprintKey: String
    private let positionService: ReaderPositionService
    private let positionStore: any ReadingPositionPersisting

    init(
        bookFingerprint: DocumentFingerprint,
        positionService: ReaderPositionService,
        positionStore: any ReadingPositionPersisting
    ) {
        bookFingerprintKey = bookFingerprint.canonicalKey
        self.positionService = positionService
        self.positionStore = positionStore
    }

    #if DEBUG
    /// The pending debounced position save, for tests.
    var pendingPositionSaveForTests: Task<Void, Never>? { positionService.debounceTaskForTests }
    #endif

    func updateLastOpened() async {
        try? await positionStore.updateLastOpened(bookFingerprintKey: bookFingerprintKey, date: Date())
    }

    func close(locator: Locator?) async {
        await onBackground(locator: locator)
        NotificationCenter.default.post(name: .readerDidClose, object: bookFingerprintKey)
    }

    func onBackground(locator: Locator?) async {
        if let locator {
            await positionService.saveNow(locator: locator)
        }
    }

    /// Task 0165: see `ReaderPositionService.holdWrites(until:)`.
    func holdPositionWrites(until barrier: Task<Void, Never>) {
        positionService.holdWrites(until: barrier)
    }

    func schedulePositionSave(locator: Locator) {
        positionService.scheduleSave(locator: locator)
    }
}
