// Purpose: Manages text-to-speech playback using AVSpeechSynthesizer (or mock).
// Tracks state (idle/speaking/paused), current reading position (UTF-16 offset),
// and speech rate.
//
// Key decisions:
// - @MainActor @Observable for SwiftUI data binding.
// - SpeechSynthesizing protocol injection for testability (no real audio in tests).
// - Rate clamped to 0.0...1.0 (AVSpeechUtterance valid range).
// - Empty/whitespace-only text is a no-op (stays idle).
// - Negative fromOffset clamped to 0; offset beyond text length is a no-op.
// - Position tracking via simulateWillSpeakRange (called by delegate in production).
//
// @coordinates-with: SpeechSynthesizing.swift, TTSControlBar.swift,
//   ReaderContainerView.swift

import AVFoundation
import Foundation
import NaturalLanguage
import os

@MainActor @Observable
final class TTSService: NSObject {

    // MARK: - State

    enum State: Sendable, Equatable {
        case idle
        case speaking
        case paused
    }

    private(set) var state: State = .idle {
        didSet { if oldValue != state { remote?.stateChanged() } }
    }
    private(set) var currentOffsetUTF16: Int = 0 {
        didSet { remote?.offsetChanged() }
    }

    // MARK: - Background audio (task 0116)

    /// Lock-screen / Control Center integration; set by the reader.
    @ObservationIgnored private(set) var remote: TTSRemoteController?
    /// True while we are paused only because the system interrupted us.
    private(set) var pausedByInterruption = false
    @ObservationIgnored private var sessionObserver: TTSSessionObserver?

    func attachRemote(_ controller: TTSRemoteController?) {
        if remote !== controller { remote?.teardown() }
        remote = controller
        controller?.stateChanged()
    }

    /// Interruption / route policy. Interruption: pause, and resume afterwards only
    /// if the system says to and nothing else paused us meanwhile. Headphones
    /// unplugged: pause and stay paused.
    func handleSessionEvent(_ event: TTSSessionEvent) {
        switch event {
        case .interruptionBegan:
            guard state == .speaking else { return }
            pause()
            pausedByInterruption = true
        case .interruptionEnded(let shouldResume):
            let wasInterrupted = pausedByInterruption
            pausedByInterruption = false
            guard wasInterrupted, shouldResume, state == .paused else { return }
            resume()
        case .oldDeviceUnavailable:
            // Headphones out must never be auto-resumed, even if an interruption
            // had already paused us.
            pausedByInterruption = false
            guard state == .speaking else { return }
            pause()
        case .ignored:
            break
        }
    }

    /// Moves to the next / previous sentence start and keeps speaking (or stays
    /// paused). Returns false when there is nowhere to go.
    @discardableResult
    func skipSentence(forward: Bool) -> Bool {
        guard state != .idle, let text = currentText else { return false }
        let target: Int
        if forward {
            guard let next = TTSSentenceNavigator.nextSentenceStart(in: text, after: currentOffsetUTF16) else { return false }
            target = next
        } else {
            target = TTSSentenceNavigator.previousSentenceStart(in: text, before: currentOffsetUTF16)
        }
        let wasPaused = state == .paused
        startSpeaking(text: text, fromOffset: target)
        if wasPaused { pause() }
        return true
    }

    /// Speech rate in AVSpeechUtterance range (0.0–1.0). Clamped on set.
    ///
    /// Bug #226 / GH #910: this is a computed `get`/`set` over `_rate`, NOT a
    /// stored property with a clamping `didSet`. Under the `@Observable` macro
    /// a `didSet` that re-assigns its own property recurses unboundedly (the
    /// macro rewrites the property into a computed accessor over a backing
    /// store, so the `didSet`'s self-assignment re-enters the synthesized
    /// setter) → stack overflow. The `get`/`set` form clamps in `set` with no
    /// observer re-entry — same pattern as `ReaderSettingsStore.backgroundOpacity`
    /// and the Bug #222 fix for `ReaderSettingsStore.autoPageTurnInterval`.
    /// Task 0151: the speed setting runs 0...`maxRate` and its label is
    /// 0.5 + 1.5 * rate (0 = 0.5x, 0.5 = 1.25x, `maxRate` = 3x). Values above 1.0
    /// are newer than older clients: they clamp to 1.0 on read.
    nonisolated static let maxRate: Float = 1.67
    /// Setting below which the AVSpeechUtterance rate equals the setting (unchanged
    /// from before task 0151); above it the rate rises linearly to the system maximum
    /// (1.0) at `maxRate`.
    nonisolated static let linearRateLimit: Float = 0.5

    nonisolated static func clampRate(_ value: Float) -> Float {
        guard value.isFinite else { return 0.5 }
        return min(max(value, 0.0), maxRate)
    }

    /// Maps the speed setting to `AVSpeechUtterance.rate` (0...1).
    nonisolated static func utteranceRate(forSpeed setting: Float) -> Float {
        let r = clampRate(setting)
        guard r > linearRateLimit else { return r }
        let t = (r - linearRateLimit) / (maxRate - linearRateLimit)
        return min(1.0, linearRateLimit + t * (1.0 - linearRateLimit))
    }

    var rate: Float {
        // The saved value wins so a change made on another screen (Settings vs the
        // reader bar, each with its own service) is picked up; `_rate` keeps SwiftUI observing.
        get { _ = _rate; return preferences.rate.map(Self.clampRate) ?? _rate }
        set {
            _rate = Self.clampRate(newValue)
            preferences.rate = _rate
            observedRate = _rate
            scheduleRateApply()
        }
    }
    private var _rate: Float = 0.5

    // MARK: - Live speed change (task 0155)

    /// How long the speed must stay put before read-aloud restarts at it, so a
    /// slider drag restarts once, when it settles.
    @ObservationIgnored private let rateApplyDelay: Duration
    @ObservationIgnored private let rateApplySleep: DebounceSleep
    @ObservationIgnored private var rateApplyTask: Task<Void, Never>?
    #if DEBUG
    /// The pending speed restart, for tests to await its completion.
    var rateApplyTaskForTests: Task<Void, Never>? { rateApplyTask }
    #endif
    /// `AVSpeechUtterance.rate` of the utterance now speaking.
    @ObservationIgnored private var activeUtteranceRate: Float?
    /// Length (UTF-16) of the word last reported by the synthesizer; 0 when unknown.
    @ObservationIgnored private var currentWordLengthUTF16 = 0

    /// An utterance's rate is fixed once it is created, so a new speed needs a new
    /// utterance. While speaking, waits for the value to settle (any source: drag,
    /// VoiceOver, Settings, sync). While paused nothing restarts: `resume()` does it.
    private func scheduleRateApply() {
        rateApplyTask?.cancel()
        rateApplyTask = nil
        guard state == .speaking else { return }
        rateApplyTask = Task { @MainActor [weak self, delay = rateApplyDelay, sleep = rateApplySleep] in
            try? await sleep(delay)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.rateApplyTask = nil
            // A pause meanwhile defers the restart to resume().
            if self.state == .speaking { self.restartAtSavedRateIfNeeded() }
        }
    }

    /// True when the utterance in flight was made at a different speed than the saved one.
    private var speedIsStale: Bool {
        guard let spoken = activeUtteranceRate else { return false }
        return spoken != Self.utteranceRate(forSpeed: rate)
    }

    /// Starts a new utterance at the saved speed from the next word (the current word
    /// when there is no next one), same session. Leaves `state` as `startSpeaking` sets it.
    /// Returns false when nothing was restarted.
    @discardableResult
    private func restartAtSavedRateIfNeeded(fromCurrentWordIfLast: Bool = false) -> Bool {
        guard state != .idle, !chunkPendingOnResume, let text = currentText, speedIsStale else { return false }
        let next = Self.nextWordStart(in: text, after: currentOffsetUTF16, wordLength: currentWordLengthUTF16)
        guard let target = next ?? (fromCurrentWordIfLast ? currentOffsetUTF16 : nil) else { return false }
        startSpeaking(text: text, fromOffset: target)
        return true
    }

    /// The speed can also change behind this service's back (Settings has its own
    /// service; sync writes the saved value): notice a different saved speed.
    private func observeSavedRate(_ center: NotificationCenter) {
        // Never `queue: .main`: that makes every off-main defaults write wait
        // for the main thread (task 0163).
        rateObserver = center.addMainActorObserver(
            forName: UserDefaults.didChangeNotification
        ) { [weak self] in
            guard let self else { return }
            // Only an actual change of the saved speed counts, and each one
            // restarts the debounce (a drag settles into one restart).
            let saved = self.savedRateSnapshot()
            guard saved != self.observedRate else { return }
            self.observedRate = saved
            self.scheduleRateApply()
        }
    }
    /// The reader this service belongs to has really closed (not just covered by
    /// a sheet): stop speaking, release the session and the lock-screen remote,
    /// remove the observers, and refuse later starts (0232).
    func readerClosed() {
        isClosed = true
        stop()
        attachRemote(nil)
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        rateObserver = nil
        if let closeObserver { closeCenter?.removeObserver(closeObserver) }
        closeObserver = nil
    }
    /// Set by `readerClosed()`; a start that was still loading must not narrate.
    private(set) var isClosed = false
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var closeCenter: NotificationCenter?
    @ObservationIgnored private var rateObserver: NSObjectProtocol?
    /// The saved speed last seen, so unrelated defaults writes are ignored.
    @ObservationIgnored private var observedRate: Float = 0.5
    private func savedRateSnapshot() -> Float { preferences.rate.map(Self.clampRate) ?? _rate }

    /// UTF-16 offset of the first word after the one starting at `offset`, or nil
    /// when there is none. Punctuation and spaces are skipped; works for text
    /// without spaces (CJK) through the system word segmenter. Searches in bounded
    /// windows, so a long gap does not hide a later word.
    static func nextWordStart(in text: String, after offset: Int, wordLength: Int = 0) -> Int? {
        let ns = text as NSString
        guard offset >= 0, offset < ns.length else { return nil }
        let step = 600
        let maxSteps = 200
        var start = offset
        // The word being spoken may run past a window: its tail in the next window
        // is not a new word.
        var continuingWord = false
        for index in 0..<maxSteps {
            guard start < ns.length else { return nil }
            let window = ns.rangeOfComposedCharacterSequences(
                for: NSRange(location: start, length: min(ns.length - start, step)))
            let slice = ns.substring(with: window)
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = slice
            var tokens: [(start: Int, end: Int)] = []
            tokenizer.enumerateTokens(in: slice.startIndex..<slice.endIndex) { range, _ in
                tokens.append((range.lowerBound.utf16Offset(in: slice), range.upperBound.utf16Offset(in: slice)))
                return tokens.count < 6
            }
            // A word starting at the offset is the current one.
            let startsInCurrentWord = (index == 0 && tokens.first?.start == 0) || (continuingWord && tokens.first?.start == 0)
            let floor = index == 0 && tokens.first?.start == 0 ? wordLength : 0
            let found = tokens.first(where: { token in
                !(startsInCurrentWord && token.start == 0) && token.start >= floor
            })
            if let found {
                let result = window.location + found.start
                return result < ns.length ? result : nil
            }
            continuingWord = tokens.last.map { $0.end >= (slice as NSString).length } ?? false
            start = window.location + window.length
        }
        return nil
    }

    // MARK: - Voices (task 0115)

    /// Bumped whenever the voice choice changes so SwiftUI pickers refresh.
    private(set) var voiceRevision: Int = 0
    /// Language code of the text being (or last) read; drives default voice + picker order.
    private(set) var activeLanguage: String = TTSService.deviceLanguageCode
    /// Voice id currently being previewed, if any.
    private(set) var previewingVoiceID: String?

    private let preferences: TTSPreferences
    private let sessionDeactivator: () -> Void
    private let audioSession: AudioSessionControlling
    private let voiceProvider: TTSVoiceProviding
    private let previewSynthesizer: SpeechSynthesizing
    private let previewDelegate = PreviewDelegate()
    private var currentText: String?
    private let log = TailLogger(subsystem: "com.elialbert.shpindle", category: "TTS")

    static var deviceLanguageCode: String {
        TTSVoiceCatalog.languageCode(Locale.current.language.languageCode?.identifier ?? "en")
    }

    var installedVoices: [TTSVoice] { voiceProvider.installedVoices() }

    /// Saved voice id for a language (nil = automatic).
    func savedVoiceID(forLanguage language: String) -> String? {
        _ = voiceRevision
        return preferences.voiceID(forLanguage: language)
    }

    /// The voice that will actually be used for a language.
    func effectiveVoice(forLanguage language: String) -> TTSVoice? {
        _ = voiceRevision
        return TTSVoiceCatalog.resolve(
            savedID: preferences.voiceID(forLanguage: language), language: language, in: installedVoices
        ).voice
    }

    /// Chooses a voice (nil = automatic) for a language. If that language is being
    /// read right now, restarts from the current word with the new voice.
    func selectVoice(_ voice: TTSVoice?, forLanguage language: String) {
        preferences.setVoiceID(voice?.id, forLanguage: language)
        voiceRevision += 1
        guard state != .idle, let text = currentText,
              TTSVoiceCatalog.languageCode(language) == TTSVoiceCatalog.languageCode(activeLanguage)
        else { return }
        let wasPaused = state == .paused
        startSpeaking(text: text, fromOffset: currentOffsetUTF16)
        if wasPaused { pause() }
    }

    /// Speaks a short sample in `voice`. Stops read-aloud first; touches no reading state.
    func preview(_ voice: TTSVoice) {
        if previewingVoiceID == voice.id { stopPreview(); return }
        stop()
        previewSynthesizer.stopSpeaking()
        configurePlaybackSession()
        let utterance = AVSpeechUtterance(string: Self.sampleSentence(forLanguage: voice.languageCode))
        utterance.rate = Self.utteranceRate(forSpeed: rate)
        utterance.voiceIdentifier = voice.id
        previewingVoiceID = voice.id
        previewSynthesizer.speak(utterance)
    }

    /// Stops any preview and releases the ducking session unless read-aloud is active.
    func stopPreview() {
        previewingVoiceID = nil
        previewSynthesizer.stopSpeaking()
        releaseSessionIfUnused()
    }

    /// Deactivates the audio session once neither read-aloud nor a preview needs it.
    private func releaseSessionIfUnused() {
        guard state == .idle, previewingVoiceID == nil else { return }
        deactivateSession()
    }

    /// Whether the voice picker sheet is up. Lives here (not in the bar) so that
    /// previewing — which stops read-aloud and hides the bar — can't dismiss it.
    var isVoicePickerPresented = false

    static func sampleSentence(forLanguage code: String) -> String {
        switch code {
        case "fr": "Voici un court exemple de cette voix."
        case "de": "Dies ist ein kurzes Beispiel für diese Stimme."
        case "es": "Este es un breve ejemplo de esta voz."
        case "it": "Questo è un breve esempio di questa voce."
        case "pt": "Este é um breve exemplo desta voz."
        case "nl": "Dit is een kort voorbeeld van deze stem."
        case "ru": "Это короткий пример этого голоса."
        case "ja": "これはこの声の短いサンプルです。"
        case "zh": "这是这个声音的简短示例。"
        case "ko": "이것은 이 음성의 짧은 샘플입니다."
        default: "This is a short sample of how this voice sounds."
        }
    }

    /// Dominant language of the text's opening, falling back to `fallback`.
    static func detectLanguage(of text: String, fallback: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(2000)))
        guard let lang = recognizer.dominantLanguage, lang != .undetermined else { return fallback }
        return TTSVoiceCatalog.languageCode(lang.rawValue)
    }

    private func configurePlaybackSession() {
        // Non-fatal: speech still plays in the foreground if this fails.
        try? TTSAudioSession.activate(audioSession)
    }

    // MARK: - Private

    private let synthesizer: SpeechSynthesizing
    private var baseOffsetUTF16: Int = 0
    /// UTF-16 offset where the chunk after the one being spoken begins.
    private var nextChunkStart: Int = 0
    /// The utterance currently being spoken; callbacks for any other
    /// utterance are stale and ignored. Its base offset is `baseOffsetUTF16`,
    /// which only changes together with this id.
    private var activeUtterance: AVSpeechUtterance?
    /// A chunk finished while paused: the next one starts on resume.
    private var chunkPendingOnResume = false
    /// Generation counter to prevent stale didCancel callbacks from clearing state
    /// during a stop→restart sequence. Incremented on each startSpeaking() call.
    private(set) var currentGeneration: Int = 0
    /// Flag set during restart to prevent didCancel from clearing state.
    private var isRestarting: Bool = false

    // MARK: - Init

    /// Creates a TTSService with a synthesizer factory for dependency injection.
    /// In production, pass `{ SystemSpeechSynthesizer() }` (or accept the default).
    /// In tests, pass `{ MockSpeechSynthesizer() }`.
    ///
    /// The default factory routes through `Self.defaultSynthesizer()` which
    /// returns `XCUITestMockSpeechSynthesizer()` when DEBUG-only
    /// `TTSTestOverride.useMockSynthesizer` is true (feature #45 WI-4e),
    /// otherwise the real `SystemSpeechSynthesizer`.
    init(
        preferences: TTSPreferences = TTSPreferences(),
        voiceProvider: TTSVoiceProviding = SystemTTSVoiceProvider(),
        previewSynthesizerFactory: (() -> SpeechSynthesizing)? = nil,
        sessionDeactivator: @escaping () -> Void = {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        },
        audioSession: AudioSessionControlling = AVAudioSession.sharedInstance(),
        notificationCenter: NotificationCenter = .default,
        rateApplyDelay: Duration = .milliseconds(350),
        rateApplySleep: @escaping DebounceSleep = DebounceSleeper.system,
        synthesizerFactory: () -> SpeechSynthesizing = { TTSService.defaultSynthesizer() }
    ) {
        self.rateApplyDelay = rateApplyDelay
        self.rateApplySleep = rateApplySleep
        self.audioSession = audioSession
        self.sessionDeactivator = sessionDeactivator
        self.preferences = preferences
        self.voiceProvider = voiceProvider
        self.synthesizer = synthesizerFactory()
        self.previewSynthesizer = previewSynthesizerFactory?() ?? TTSService.defaultSynthesizer()
        super.init()
        if let saved = preferences.rate { _rate = Self.clampRate(saved) }
        previewDelegate.onDone = { [weak self] in
            self?.previewingVoiceID = nil
            self?.releaseSessionIfUnused()
        }
        previewSynthesizer.delegateTarget = previewDelegate

        // Feature #72 WI-0: wire the delegate generically via the protocol's
        // `delegateTarget` — works for ANY `SpeechSynthesizing` (on-device,
        // XCUITest mock, and other injected synthesizers)
        // without type-casing. Previously only `SystemSpeechSynthesizer` /
        // `XCUITestMockSpeechSynthesizer` were special-cased, so a new adapter
        // would silently receive no callbacks.
        synthesizer.delegateTarget = self
        observedRate = savedRateSnapshot()
        observeSavedRate(.default)
        closeCenter = notificationCenter
        closeObserver = notificationCenter.addMainActorObserver(forName: .readerPopped) { [weak self] in
            self?.readerClosed()
        }
        sessionObserver = TTSSessionObserver(center: notificationCenter) { [weak self] event in
            self?.handleSessionEvent(event)
        }
    }

    static func defaultSynthesizer() -> SpeechSynthesizing {
        #if DEBUG
        if TTSTestOverride.useMockSynthesizer {
            return XCUITestMockSpeechSynthesizer()
        }
        #endif
        return SystemSpeechSynthesizer()
    }

    // MARK: - Public API

    /// Starts speaking the given text from the specified UTF-16 offset.
    /// Empty or whitespace-only text is a no-op. Negative offset clamped to 0.
    /// Offset beyond text length is a no-op.
    /// If the offset lands inside a surrogate pair, it is aligned forward to the
    /// next valid character boundary to prevent crashes.
    func startSpeaking(text: String, fromOffset: Int = 0) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Configure audio session for TTS playback (bug #96)
        configurePlaybackSession()

        let clampedOffset = max(fromOffset, 0)

        // Validate offset is within text
        let utf16Count = text.utf16.count
        guard clampedOffset < utf16Count else { return }

        // Increment generation to invalidate any pending didCancel from old utterance
        currentGeneration += 1

        // Set restarting flag to prevent didCancel from clearing state
        isRestarting = true
        // Stop any current speech.
        activeUtterance = nil
        chunkPendingOnResume = false
        // The outgoing utterance's didCancel carries its own identity, which no
        // longer matches `activeUtterance`, so it is ignored as stale.
        synthesizer.stopSpeaking()
        isRestarting = false

        // Align a landing inside a surrogate pair (low surrogate) forward.
        var safeOffset = clampedOffset
        if UTF16.isTrailSurrogate((text as NSString).character(at: safeOffset)) {
            safeOffset += 1
            if safeOffset >= utf16Count { return }
        }

        currentOffsetUTF16 = safeOffset

        if currentText != text { followIndex = nil }
        currentText = text
        activeLanguage = Self.detectLanguage(of: text, fallback: activeLanguage)
        let resolution = TTSVoiceCatalog.resolve(
            savedID: preferences.voiceID(forLanguage: activeLanguage),
            language: activeLanguage, in: installedVoices)
        if resolution.savedVoiceMissing {
            log.info("Saved voice for \(self.activeLanguage, privacy: .public) is no longer installed; using best available")
        }
        speakChunk(from: safeOffset)
        state = .speaking
    }

    /// Speaks one bounded chunk of `currentText` starting at `start` (UTF-16).
    /// Whole-book utterances crashed TextToSpeech.framework (task 0116).
    private func speakChunk(from start: Int) {
        guard let text = currentText else { return }
        let ns = text as NSString
        let end = TTSChunker.chunkEnd(in: ns, from: start)
        baseOffsetUTF16 = start
        nextChunkStart = end
        speakUtterance(ns.substring(with: NSRange(location: start, length: end - start)))
    }

    private func speakUtterance(_ chunk: String) {
        let resolution = TTSVoiceCatalog.resolve(
            savedID: preferences.voiceID(forLanguage: activeLanguage),
            language: activeLanguage, in: installedVoices)
        let utterance = AVSpeechUtterance(string: chunk)
        utterance.rate = Self.utteranceRate(forSpeed: rate)
        activeUtteranceRate = utterance.rate
        currentWordLengthUTF16 = 0
        utterance.voiceIdentifier = resolution.voice?.id
        activeUtterance = utterance
        #if DEBUG
        ReaderRenderRecorder.readAloudEngine(
            "utterance", length: (chunk as NSString).length,
            rate: Double(utterance.rate), speed: Double(rate))
        #endif
        synthesizer.speak(utterance)
    }

    /// A chunk finished: speak the next one, or go idle at the end of the text.
    func handleChunkFinished() {
        let hasMore = currentText.map { nextChunkStart < $0.utf16.count } ?? false
        if hasMore {
            if state == .speaking { speakChunk(from: nextChunkStart); return }
            if state == .paused { chunkPendingOnResume = true; return }
        }
        activeUtterance = nil
        chunkPendingOnResume = false
        state = .idle
        releaseSessionIfUnused()
    }

    // MARK: - Read-aloud sessions (task 0126)

    /// Set by the reader host: where read-aloud should start on the page shown
    /// now (the first visible text). Nil when the host can't tell.
    @ObservationIgnored var startAnchorProvider: (@MainActor () async -> TTSStartAnchor?)?

    /// Bumped each time the user starts reading at a new place (Read aloud, or
    /// Read on a selection). Skips and voice changes keep the same session. The
    /// reader's follow-along restarts from the page on screen when it changes.
    private(set) var readingStartRevision = 0
    /// UTF-16 offset the current session started at (its follow-along floor).
    @ObservationIgnored private(set) var readingStartOffset = 0

    /// Task 0126 r2: the spoken text at `offset`, inside `section`, as a quote the
    /// reader can place on the rendered page.
    func spokenQuote(at offset: Int, within section: NSRange) -> TTSSpokenQuote? {
        guard let currentText else { return nil }
        return TTSStartOffset.spokenQuote(in: currentText, at: offset, within: section)
    }

    /// Task 0133 review r1: top of the read-aloud bar in window points while it
    /// is up (set by the reader). The bar is drawn over the page, so words
    /// under it are not visible: the follow-along turns the page before them.
    @ObservationIgnored var readAloudBarTop: CGFloat?
    /// Task 0133 review r2: the bar is tucked away so the spoken line under it
    /// shows. Playback goes on; the bar comes back after the next page turn
    /// or on pause.
    var isReadAloudBarCollapsed = false

    /// Task 0133: the chapter text the follow-along last searched, kept while
    /// the same text and chapter are read.
    @ObservationIgnored private var followIndex: TTSCompactText?

    /// Task 0133: the spoken sentence at `offset`, inside `section`, for the
    /// page to place and underline.
    func followSpan(at offset: Int, within section: NSRange) -> TTSFollowSpan? {
        guard let currentText else { return nil }
        let ns = currentText as NSString
        guard section.location >= 0, section.length > 0,
              section.location + section.length <= ns.length else { return nil }
        if followIndex?.section != section {
            followIndex = TTSCompactText(text: ns, section: section)
        }
        guard let followIndex else { return nil }
        return TTSFollowSpan.make(in: ns, compact: followIndex, at: offset)
    }

    /// UTF-16 length of the text being read (0 when idle).
    var textLengthUTF16: Int { currentText?.utf16.count ?? 0 }

    /// Starts a user-requested read-aloud session at `fromOffset` of `text`.
    func startReading(text: String, fromOffset: Int) {
        guard !isClosed else { return }
        isReadAloudBarCollapsed = false
        startSpeaking(text: text, fromOffset: fromOffset)
        guard state == .speaking else { return }
        readingStartOffset = currentOffsetUTF16
        readingStartRevision += 1
    }

    /// Pauses speech. No-op if not currently speaking.
    func pause() {
        // A manual pause owns the paused state even if an interruption got there first.
        pausedByInterruption = false
        guard state == .speaking else { return }
        synthesizer.pauseSpeaking()
        state = .paused
    }

    /// Resumes paused speech. No-op if not currently paused.
    func resume() {
        guard state == .paused else { return }
        pausedByInterruption = false
        // A manual / lock-screen resume after an interruption that didn't ask
        // us to resume: the session may be inactive (0232).
        configurePlaybackSession()
        if chunkPendingOnResume {
            chunkPendingOnResume = false
            state = .speaking
            speakChunk(from: nextChunkStart)
            return
        }
        // The speed changed while paused: speak on from the next word at the new one.
        if restartAtSavedRateIfNeeded(fromCurrentWordIfLast: true) { return }
        synthesizer.continueSpeaking()
        state = .speaking
    }

    /// Stops speech and returns to idle. No-op if already idle.
    func stop() {
        guard state != .idle else { return }
        rateApplyTask?.cancel()
        rateApplyTask = nil
        pausedByInterruption = false
        synthesizer.stopSpeaking()
        activeUtterance = nil
        chunkPendingOnResume = false
        state = .idle
        currentOffsetUTF16 = 0
        baseOffsetUTF16 = 0
        currentText = nil
        followIndex = nil
        isReadAloudBarCollapsed = false

        // Release audio session so other audio resumes (bug #96 audit)
        deactivateSession()
    }

    private func deactivateSession() {
        sessionDeactivator()
    }

    // MARK: - Position Tracking

    /// Called by the speech synthesizer delegate when it is about to speak a range.
    /// `location` and `length` are relative to the utterance text.
    /// `fromOffset` is the base offset to add (= baseOffsetUTF16 in production).
    func simulateWillSpeakRange(location: Int, length: Int, fromOffset: Int) {
        currentOffsetUTF16 = fromOffset + location
        currentWordLengthUTF16 = max(length, 0)
    }

    // MARK: - Cancel Handling

    /// Handles a cancelled utterance callback. If the generation matches the current
    /// generation, transitions to idle. If it doesn't match (stale cancel from a
    /// previous utterance during restart), the callback is ignored.
    func handleCancelledUtterance(generation: Int) {
        guard generation == currentGeneration else { return }
        state = .idle
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension TTSService: AVSpeechSynthesizerDelegate {

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        let location = characterRange.location
        let length = characterRange.length
        // Premium voices can report no/invalid ranges at utterance edges.
        guard location != NSNotFound, location >= 0 else { return }
        // Retain the utterance across the hop: comparing by identity is only safe
        // while the object is alive (a freed address could be reused).
        nonisolated(unsafe) let id = utterance
        Task { @MainActor in
            guard self.activeUtterance === id else { return }
            self.simulateWillSpeakRange(
                location: location,
                length: length,
                fromOffset: self.baseOffsetUTF16
            )
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        // Retain the utterance across the hop: comparing by identity is only safe
        // while the object is alive (a freed address could be reused).
        nonisolated(unsafe) let id = utterance
        Task { @MainActor in
            guard self.activeUtterance === id else { return }
            self.handleChunkFinished()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        // Retain the utterance across the hop: comparing by identity is only safe
        // while the object is alive (a freed address could be reused).
        nonisolated(unsafe) let id = utterance
        Task { @MainActor in
            // A cancel for any utterance other than the active one is stale: the
            // outgoing utterance of a restart/stop. A cancel of the ACTIVE
            // utterance is terminal — an external stop or a synthesizer FAILURE
            // mid-speech (feature #72 WI-5) — so return to idle rather than
            // leaving the bar wedged in .speaking with no audio.
            guard self.activeUtterance === id else { return }
            self.activeUtterance = nil
            self.chunkPendingOnResume = false
            self.state = .idle
        }
    }
}


/// Receives preview-synthesizer completion without touching read-aloud state.
/// Only `didFinish` is handled: a cancel is always caused by our own stop/restart,
/// which manages `previewingVoiceID` itself.
@MainActor
private final class PreviewDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onDone: (() -> Void)?
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.onDone?() }
    }
}

extension Notification.Name {
    /// Posted by the library when the pushed reader is popped (the book really
    /// closed). Not tied to the reader's onDisappear, which also fires when a
    /// full-screen sheet covers it (0232).
    static let readerPopped = Notification.Name("shpindle.readerPopped")
}
