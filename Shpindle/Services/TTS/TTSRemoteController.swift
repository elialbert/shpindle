// Purpose: Task 0116 — lock-screen / Control Center integration for read-aloud:
// now-playing info (book, chapter, cover) and remote commands (play, pause,
// toggle, skip by sentence).
//
// Key decisions:
// - Commands are registered only while read-aloud is active, and removed (with
//   the now-playing info) when it stops, so we never hold the lock screen idle.
// - Skip = next/previous *sentence* (sentence boundaries are exact; a 15 s skip
//   would need a time model the synthesizer doesn't have).
// - The system pieces sit behind `NowPlayingSink` / `RemoteCommandRegistering`
//   so tests drive handlers and read the published info directly.
//
// @coordinates-with: TTSService.swift, TTSSentenceNavigator.swift

import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

struct TTSNowPlayingMetadata {
    var bookTitle: String
    var author: String?
    /// Loaded lazily, once, when the info is first published.
    var cover: (@MainActor () -> Any?)?
}

protocol NowPlayingSink: AnyObject {
    var info: [String: Any]? { get set }
}

final class SystemNowPlayingSink: NowPlayingSink {
    var info: [String: Any]? {
        get { MPNowPlayingInfoCenter.default().nowPlayingInfo }
        set { MPNowPlayingInfoCenter.default().nowPlayingInfo = newValue }
    }
}

/// The closures a command registrar routes lock-screen taps to.
struct TTSRemoteHandlers {
    var play: @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
    var pause: @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
    var toggle: @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
    var next: @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
    var previous: @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
}

@MainActor
protocol RemoteCommandRegistering: AnyObject {
    func register(_ handlers: TTSRemoteHandlers)
    func unregister()
}

@MainActor
final class SystemRemoteCommandRegistrar: RemoteCommandRegistering {
    private var targets: [(MPRemoteCommand, Any)] = []
    #if DEBUG
    /// Task 0158: the exact callback handed to MediaPlayer for the toggle command.
    private(set) var debugToggleCallback: (@Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus)?
    #endif

    func register(_ handlers: TTSRemoteHandlers) {
        unregister()
        let c = MPRemoteCommandCenter.shared()
        func add(_ cmd: MPRemoteCommand, _ h: @escaping @MainActor @Sendable () -> MPRemoteCommandHandlerStatus) {
            cmd.isEnabled = true
            // Hop to the main actor instead of assuming we are already on it;
            // the command is reported handled either way.
            let callback = Self.commandHandler(h)
            let token = cmd.addTarget(handler: callback)
            targets.append((cmd, token))
            #if DEBUG
            if cmd === c.togglePlayPauseCommand { debugToggleCallback = callback }
            #endif
        }
        add(c.playCommand, handlers.play)
        add(c.pauseCommand, handlers.pause)
        add(c.togglePlayPauseCommand, handlers.toggle)
        add(c.nextTrackCommand, handlers.next)
        add(c.previousTrackCommand, handlers.previous)
    }

    /// Built nonisolated: MediaPlayer invokes the handler on its own queue, and a
    /// closure formed inside this @MainActor class would inherit main-actor
    /// isolation and trap at runtime (Swift 6 executor assertion).
    nonisolated static func commandHandler(
        _ h: @escaping @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
    ) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in dispatch(h) }
    }

    nonisolated static func dispatch(
        _ h: @escaping @MainActor @Sendable () -> MPRemoteCommandHandlerStatus
    ) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor in _ = h() }
        return .success
    }

    func unregister() {
        for (cmd, token) in targets { cmd.removeTarget(token) }
        #if DEBUG
        debugToggleCallback = nil
        #endif
        targets.removeAll()
    }
}

@MainActor
final class TTSRemoteController {
    private weak var service: TTSService?
    private let sink: NowPlayingSink
    private let registrar: RemoteCommandRegistering
    private var metadata: TTSNowPlayingMetadata
    private var cachedCover: Any?
    private var coverLoaded = false
    private var installed = false
    private var lastChapter: String?

    /// Chapter label for a flat text offset (set by the reader host once it knows the spine).
    var chapterLabel: ((Int) -> String?)?

    init(service: TTSService, metadata: TTSNowPlayingMetadata,
         sink: NowPlayingSink = SystemNowPlayingSink(),
         registrar: RemoteCommandRegistering = SystemRemoteCommandRegistrar()) {
        self.service = service
        self.metadata = metadata
        self.sink = sink
        self.registrar = registrar
    }

    // MARK: - Lifecycle

    /// Removes the remote-command targets and now-playing info. Call when the
    /// service or reader goes away so stale handlers never outlive them.
    func teardown() {
        registrar.unregister()
        installed = false
        sink.info = nil
        lastChapter = nil
    }

    /// Call whenever the service state changes.
    func stateChanged() {
        guard let service else { return }
        if service.state == .idle {
            if installed { registrar.unregister(); installed = false }
            sink.info = nil
            lastChapter = nil
            return
        }
        if !installed {
            registrar.register(TTSRemoteHandlers(
                play: { [weak self] in self?.handlePlay() ?? .commandFailed },
                pause: { [weak self] in self?.handlePause() ?? .commandFailed },
                toggle: { [weak self] in self?.handleToggle() ?? .commandFailed },
                next: { [weak self] in self?.handleNext() ?? .commandFailed },
                previous: { [weak self] in self?.handlePrevious() ?? .commandFailed }))
            installed = true
        }
        publish()
    }

    /// Call as the spoken offset moves; republishes only when the chapter changed.
    func offsetChanged() {
        guard installed, let service, service.state != .idle else { return }
        let chapter = chapterLabel?(service.currentOffsetUTF16)
        if chapter != lastChapter { publish() }
    }

    // MARK: - Handlers

    func handlePlay() -> MPRemoteCommandHandlerStatus {
        guard let service, service.state != .idle else { return .noActionableNowPlayingItem }
        service.resume()
        return .success
    }

    func handlePause() -> MPRemoteCommandHandlerStatus {
        guard let service, service.state != .idle else { return .noActionableNowPlayingItem }
        service.pause()
        return .success
    }

    func handleToggle() -> MPRemoteCommandHandlerStatus {
        guard let service else { return .commandFailed }
        switch service.state {
        case .speaking: service.pause()
        case .paused: service.resume()
        case .idle: return .noActionableNowPlayingItem
        }
        #if DEBUG
        if debugLogNextToggle {
            debugLogNextToggle = false
            ReaderRenderRecorder.readAloudEngine("remote", source: "toggle", detail: "\(service.state)")
        }
        #endif
        return .success
    }

    func handleNext() -> MPRemoteCommandHandlerStatus {
        guard let service, service.state != .idle else { return .noActionableNowPlayingItem }
        return service.skipSentence(forward: true) ? .success : .noSuchContent
    }

    func handlePrevious() -> MPRemoteCommandHandlerStatus {
        guard let service, service.state != .idle else { return .noActionableNowPlayingItem }
        return service.skipSentence(forward: false) ? .success : .noSuchContent
    }

    // MARK: - Now playing

    private func publish() {
        guard let service else { return }
        if !coverLoaded { cachedCover = metadata.cover?(); coverLoaded = true }
        let chapter = chapterLabel?(service.currentOffsetUTF16)
        lastChapter = chapter
        sink.info = Self.info(metadata: metadata, chapter: chapter,
                              playing: service.state == .speaking, cover: cachedCover)
        #if DEBUG
        debugRecordNowPlaying()
        #endif
    }

    #if DEBUG
    /// Task 0158: set by the probe so the real toggle handler records the state it
    /// reached, in order, once it has run.
    private var debugLogNextToggle = false

    /// Task 0158: logs the published info and calls its artwork closure from a
    /// background queue, as MediaPlayer does (a main-actor closure traps there, #130).
    private func debugRecordNowPlaying() {
        guard ReaderRenderRecorder.isRecording else { return }
        let artwork = sink.info?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
        ReaderRenderRecorder.readAloudEngine("nowPlaying", check: artwork != nil)
        guard let artwork else { return }
        nonisolated(unsafe) let art = artwork
        DispatchQueue.global().async {
            let found = art.image(at: CGSize(width: 64, height: 64)) != nil
            Task { @MainActor in ReaderRenderRecorder.readAloudEngine("artwork", check: found) }
        }
    }

    /// Task 0158: invokes the callback registered with MediaPlayer for the toggle
    /// command from a background queue, as MediaPlayer does, then records the
    /// resulting service state once the main actor has run the command.
    func debugFireRemoteToggle() {
        guard let callback = (registrar as? SystemRemoteCommandRegistrar)?.debugToggleCallback else {
            ReaderRenderRecorder.readAloudEngine("remote", source: "toggle", detail: "no callback")
            return
        }
        // MPRemoteCommandEvent.init() raises, and the callback ignores its event,
        // so pass an allocated-only instance (nothing reads it).
        let event = (MPRemoteCommandEvent.perform(NSSelectorFromString("alloc"))?
            .takeUnretainedValue() as? MPRemoteCommandEvent)
        nonisolated(unsafe) let placeholder = event
        debugLogNextToggle = true
        DispatchQueue.global().async {
            guard let placeholder else { return }
            _ = callback(placeholder)
        }
    }
    #endif

    nonisolated static func info(metadata: TTSNowPlayingMetadata, chapter: String?,
                     playing: Bool, cover: Any?) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: chapter ?? metadata.bookTitle,
            MPMediaItemPropertyAlbumTitle: metadata.bookTitle,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let author = metadata.author, !author.isEmpty { info[MPMediaItemPropertyArtist] = author }
        #if canImport(UIKit)
        if let image = cover as? UIImage { info[MPMediaItemPropertyArtwork] = artwork(for: image) }
        #endif
        return info
    }

    #if canImport(UIKit)
    /// MediaPlayer calls the artwork closure on its own access queue. It must be
    /// formed in a nonisolated context, or it inherits @MainActor and traps.
    nonisolated static func artwork(for image: UIImage) -> MPMediaItemArtwork {
        nonisolated(unsafe) let image = image  // immutable, read-only after creation
        return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }
    #endif
}
