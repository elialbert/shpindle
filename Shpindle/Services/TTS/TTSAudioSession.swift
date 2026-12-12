// Purpose: Task 0116 — the audio session read-aloud runs under, and the pure
// parsing of the system's interruption / route-change notifications.
//
// Key decisions:
// - `.playback` + `.spokenAudio`, no mixing: speech keeps going when the screen
//   locks (needs the `audio` background mode) and other audio is paused, then
//   resumed through `.notifyOthersOnDeactivation`.
// - `AudioSessionControlling` lets tests assert category/mode without hardware.
//
// @coordinates-with: TTSService.swift, TTSRemoteController.swift

import AVFoundation
import Foundation

protocol AudioSessionControlling: AnyObject {
    func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                     options: AVAudioSession.CategoryOptions) throws
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

extension AVAudioSession: AudioSessionControlling {}

enum TTSAudioSession {
    static let category: AVAudioSession.Category = .playback
    static let mode: AVAudioSession.Mode = .spokenAudio
    static let options: AVAudioSession.CategoryOptions = []

    /// Configures and activates the session for read-aloud.
    static func activate(_ session: AudioSessionControlling) throws {
        try session.setCategory(category, mode: mode, options: options)
        try session.setActive(true, options: [])
    }
}

/// What the system told us about the audio session.
enum TTSSessionEvent: Equatable, Sendable {
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    /// Headphones / external route went away.
    case oldDeviceUnavailable
    case ignored

    static func parse(_ notification: Notification) -> TTSSessionEvent {
        let info = notification.userInfo
        switch notification.name {
        case AVAudioSession.interruptionNotification:
            guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return .ignored }
            switch type {
            case .began: return .interruptionBegan
            case .ended:
                let optionsRaw = info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let resume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
                return .interruptionEnded(shouldResume: resume)
            @unknown default: return .ignored
            }
        case AVAudioSession.routeChangeNotification:
            guard let raw = info?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable else { return .ignored }
            return .oldDeviceUnavailable
        default:
            return .ignored
        }
    }
}

/// Feeds session notifications to a handler on the main actor. Holds the
/// observing tasks and cancels them on deinit.
@MainActor
final class TTSSessionObserver {
    private var tasks: [Task<Void, Never>] = []

    init(center: NotificationCenter = .default, handler: @escaping @MainActor (TTSSessionEvent) -> Void) {
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            tasks.append(Task { @MainActor in
                for await note in center.notifications(named: name) {
                    handler(TTSSessionEvent.parse(note))
                }
            })
        }
    }

    deinit { tasks.forEach { $0.cancel() } }
}
