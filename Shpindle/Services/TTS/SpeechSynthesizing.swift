// Purpose: Protocol abstracting AVSpeechSynthesizer for testability.
// Allows injecting a mock in unit tests while using the real synthesizer in production.
//
// Key decisions:
// - Minimal surface: speak, pause, resume, stop + state queries.
// - SpeechUtteranceProtocol wraps AVSpeechUtterance for the same reason.
// - Protocols are not @MainActor — synthesizer can be used from any context.
//
// @coordinates-with: TTSService.swift

import AVFoundation

/// Protocol for utterance configuration, abstracting AVSpeechUtterance.
protocol SpeechUtteranceProtocol {
    var speechString: String { get }
    var rate: Float { get set }
    var pitchMultiplier: Float { get set }
    var volume: Float { get set }
    /// Task 0115: identifier of the `AVSpeechSynthesisVoice` to speak with
    /// (nil = system default). An id rather than the voice object so mocks can
    /// record it without installed voices.
    var voiceIdentifier: String? { get set }
}

/// Protocol abstracting AVSpeechSynthesizer for dependency injection.
protocol SpeechSynthesizing: AnyObject {
    var isSpeaking: Bool { get }
    var isPaused: Bool { get }

    /// The `AVSpeechSynthesizerDelegate` `TTSService` sets to receive progress
    /// callbacks (`willSpeakRange` for highlight/scroll, `didFinish`,
    /// `didCancel`). Feature #72 WI-0: hoisted from the concrete
    /// `SystemSpeechSynthesizer` onto the protocol so `TTSService` can wire the
    /// delegate for ANY synthesizer (the on-device synth, the XCUITest mock,
    /// and other injected synthesizers) without type-casing.
    var delegateTarget: AVSpeechSynthesizerDelegate? { get set }

    func speak(_ utterance: SpeechUtteranceProtocol)
    @discardableResult func pauseSpeaking() -> Bool
    @discardableResult func continueSpeaking() -> Bool
    @discardableResult func stopSpeaking() -> Bool
}

// MARK: - AVFoundation Conformances

/// AVSpeechUtterance already has speechString, rate, pitchMultiplier, volume.
/// `voiceIdentifier` remembers the requested id (associated object) even when the
/// voice isn't installed, so it stays observable in tests and logs.
private nonisolated(unsafe) var requestedVoiceIDKey: UInt8 = 0

extension AVSpeechUtterance: SpeechUtteranceProtocol {
    var voiceIdentifier: String? {
        get { objc_getAssociatedObject(self, &requestedVoiceIDKey) as? String }
        set {
            objc_setAssociatedObject(self, &requestedVoiceIDKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC)
            voice = newValue.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
        }
    }
}

// MARK: - XCUITest override flag

#if DEBUG
/// Feature #45 WI-4e. Set to `true` by `ShpindleApp.init` when the
/// `--tts-test-mode` launch arg is present. Read by `TTSService` at
/// construction time to choose between `SystemSpeechSynthesizer` and
/// `XCUITestMockSpeechSynthesizer`. The flag is written exactly once per
/// process at App.init (defensively, both branches) and read on the
/// same MainActor in TTSService.init — no cross-actor write contention.
@MainActor
enum TTSTestOverride {
    static var useMockSynthesizer: Bool = false
}
#endif

/// Wrapper that adapts AVSpeechSynthesizer to SpeechSynthesizing protocol.
/// AVSpeechSynthesizer's speak() takes AVSpeechUtterance, not our protocol,
/// so we wrap it.
final class SystemSpeechSynthesizer: NSObject, SpeechSynthesizing {
    let synthesizer = AVSpeechSynthesizer()

    /// Delegate forwarding: TTSService sets this to receive callbacks.
    weak var delegateTarget: AVSpeechSynthesizerDelegate? {
        didSet { synthesizer.delegate = delegateTarget }
    }

    var isSpeaking: Bool { synthesizer.isSpeaking }
    var isPaused: Bool { synthesizer.isPaused }

    func speak(_ utterance: SpeechUtteranceProtocol) {
        if let avUtterance = utterance as? AVSpeechUtterance {
            synthesizer.speak(avUtterance)
        }
    }

    @discardableResult
    func pauseSpeaking() -> Bool {
        synthesizer.pauseSpeaking(at: .immediate)
    }

    @discardableResult
    func continueSpeaking() -> Bool {
        synthesizer.continueSpeaking()
    }

    @discardableResult
    func stopSpeaking() -> Bool {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
