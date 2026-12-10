// Purpose: Applies `KeepAwakePolicy` to `UIApplication.isIdleTimerDisabled`
// while a reader is on screen (task 0094). One controller per reader view.
//
// Hooks (ReaderContainerView): appear/disappear, scenePhase, TTS state,
// `.readerPositionDidChange` (page turn / scroll), `.readerContentTapped`.

import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class KeepAwakeController {
    private let setting: () -> KeepAwakeSetting
    private let now: () -> Date
    private let apply: @MainActor (Bool) -> Void
    private var readerVisible = false
    private var appActive = true
    private var isSpeaking = false
    private var lastInteraction: Date
    private var expiryTask: Task<Void, Never>?
    private(set) var isDisabled = false

    init(
        setting: @escaping () -> KeepAwakeSetting,
        now: @escaping () -> Date = Date.init,
        apply: @escaping @MainActor (Bool) -> Void = { KeepAwakeController.applyToApplication($0) }
    ) {
        self.setting = setting
        self.now = now
        self.apply = apply
        self.lastInteraction = now()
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

    /// Re-evaluates the policy; also called by the expiry timer and by tests.
    func refresh() {
        let policy = KeepAwakePolicy(
            setting: setting(), readerVisible: readerVisible, appActive: appActive,
            isSpeaking: isSpeaking, lastInteraction: lastInteraction)
        let current = now()
        let disable = policy.shouldDisableIdleTimer(now: current)
        if disable != isDisabled {
            isDisabled = disable
            apply(disable)
        }
        expiryTask?.cancel()
        expiryTask = nil
        if disable, let remaining = policy.secondsUntilExpiry(now: current) {
            expiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining + 0.5))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }
}
