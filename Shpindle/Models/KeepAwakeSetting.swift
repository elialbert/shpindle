// Purpose: The "Keep screen awake" reading preference (task 0094) and the
// pure policy that decides whether the idle timer should be disabled.
//
// @coordinates-with: ReaderSettingsStore.swift, KeepAwakeController.swift

import Foundation

enum KeepAwakeSetting: String, Codable, Sendable, Hashable, CaseIterable {
    case off
    case tenMinutes
    case thirtyMinutes
    case always

    static let `default`: KeepAwakeSetting = .thirtyMinutes

    var title: String {
        switch self {
        case .off: "Off"
        case .tenMinutes: "10 min"
        case .thirtyMinutes: "30 min"
        case .always: "Always"
        }
    }

    /// Seconds of inactivity after which the normal auto-lock returns.
    /// nil = never expires (`always`); 0 = never keeps awake (`off`).
    var window: TimeInterval? {
        switch self {
        case .off: 0
        case .tenMinutes: 10 * 60
        case .thirtyMinutes: 30 * 60
        case .always: nil
        }
    }
}

/// Pure decision logic. No clock or UIKit access.
struct KeepAwakePolicy: Sendable, Equatable {
    var setting: KeepAwakeSetting
    var readerVisible: Bool
    var appActive: Bool
    var isSpeaking: Bool
    var lastInteraction: Date

    func shouldDisableIdleTimer(now: Date) -> Bool {
        guard readerVisible, appActive else { return false }
        switch setting {
        case .off: return false
        case .always: return true
        case .tenMinutes, .thirtyMinutes:
            if isSpeaking { return true }
            guard let window = setting.window else { return true }
            return now.timeIntervalSince(lastInteraction) < window
        }
    }

    /// Seconds until the policy flips to "allow auto-lock", if it will.
    func secondsUntilExpiry(now: Date) -> TimeInterval? {
        guard readerVisible, appActive, !isSpeaking,
              let window = setting.window, window > 0 else { return nil }
        let remaining = window - now.timeIntervalSince(lastInteraction)
        return remaining > 0 ? remaining : nil
    }
}
