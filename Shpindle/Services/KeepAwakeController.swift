// Purpose: Applies `KeepAwakePolicy` to `UIApplication.isIdleTimerDisabled`
// while a reader is on screen (task 0094). One controller per reader view.
// Task 0097: the idle timer is shared app state, so controllers don't write it
// directly — they hold a token in `KeepAwakeOwnership`, and only the first
// acquire disables and the last release re-enables auto-lock. Overlapping
// readers or a double onAppear can no longer flip it under each other.
//
// Hooks (ReaderKeepAwakeModifier): appear/disappear, scenePhase, TTS state,
// reader activity (position change, taps, selection, sheets, setting change).

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Reference-counted owner of the app-wide idle-timer-disabled flag.
@MainActor
final class KeepAwakeOwnership {
    static let shared = KeepAwakeOwnership()

    private let apply: @MainActor (Bool) -> Void
    private var owners: Set<UUID> = []

    init(apply: @escaping @MainActor (Bool) -> Void = { KeepAwakeController.applyToApplication($0) }) {
        self.apply = apply
    }

    var ownerCount: Int { owners.count }

    func acquire(_ token: UUID) {
        let wasEmpty = owners.isEmpty
        owners.insert(token)
        if wasEmpty { apply(true) }
    }

    func release(_ token: UUID) {
        guard owners.remove(token) != nil else { return }
        if owners.isEmpty { apply(false) }
    }
}

@MainActor
final class KeepAwakeController {
    private let setting: () -> KeepAwakeSetting
    private let now: () -> Date
    private let ownership: KeepAwakeOwnership
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let token = UUID()
    private var readerVisible = false
    private var appActive = true
    private var isSpeaking = false
    private var lastInteraction: Date
    private var expiryTask: Task<Void, Never>?
    private(set) var isDisabled = false
    private var lastSetting: KeepAwakeSetting

    init(
        setting: @escaping () -> KeepAwakeSetting,
        now: @escaping () -> Date = Date.init,
        ownership: KeepAwakeOwnership = .shared,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.setting = setting
        self.now = now
        self.ownership = ownership
        self.sleep = sleep
        self.lastInteraction = now()
        self.lastSetting = setting()
    }

    deinit {
        // A controller dropped without `readerDisappeared()` must not leave the
        // idle timer disabled forever. Hop to the main actor to release.
        let ownership = self.ownership, token = self.token
        Task { @MainActor in ownership.release(token) }
    }

    static func applyToApplication(_ disabled: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }

    func readerAppeared() { readerVisible = true; lastInteraction = now(); refresh() }
    func readerDisappeared() { readerVisible = false; refresh() }
    func setAppActive(_ active: Bool) {
        appActive = active
        if active { lastInteraction = now() }
        refresh()
    }
    func setSpeaking(_ speaking: Bool) {
        isSpeaking = speaking
        if !speaking { lastInteraction = now() }
        refresh()
    }
    func interaction() { lastInteraction = now(); refresh() }

    /// Picks up a changed preference immediately (restarting the window).
    /// Cheap no-op when the setting is unchanged, so it can run on every
    /// UserDefaults change notification.
    func refreshSetting() {
        let current = setting()
        guard current != lastSetting else { return }
        lastSetting = current
        interaction()
    }

    /// Releases ownership and stops the timer. Idempotent.
    func invalidate() {
        readerVisible = false
        refresh()
    }

    /// Re-evaluates the policy; also called by the expiry timer and by tests.
    func refresh() {
        let policy = KeepAwakePolicy(
            setting: setting(), readerVisible: readerVisible, appActive: appActive,
            isSpeaking: isSpeaking, lastInteraction: lastInteraction)
        let current = now()
        let disable = policy.shouldDisableIdleTimer(now: current)
        if disable != isDisabled {
            isDisabled = disable
            if disable { ownership.acquire(token) } else { ownership.release(token) }
        }
        expiryTask?.cancel()
        expiryTask = nil
        if disable, let remaining = policy.secondsUntilExpiry(now: current) {
            let sleep = self.sleep
            expiryTask = Task { [weak self] in
                try? await sleep(remaining + 0.5)
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }
}
