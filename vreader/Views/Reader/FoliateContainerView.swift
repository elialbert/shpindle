// Purpose: host wrapper for the AZW3/MOBI renderer. Wraps `FoliateSpikeView`
// (the live AZW3/MOBI host) with the shared bottom chrome, TOC relay,
// navigation seek relay and reading-position / session persistence.
//
// Sits in `ReaderContainerView`'s `.foliateWeb` dispatch branch.
//
// Key decisions:
// - View-layer state only; position persistence lives in `+Position`, the
//   bottom chrome in `+BottomChrome`.
// - Toolbar buttons post `.readerOpen*` notifications that
//   `ReaderContainerView` already observes, so no closures are plumbed here.
//
// @coordinates-with: FoliateSpikeView.swift, FoliateContainerView+Position.swift,
//   FoliateContainerView+BottomChrome.swift, FoliateTOCConverter.swift,
//   FoliateNavSeek.swift, ReaderNotifications.swift

#if canImport(UIKit)
import SwiftUI
import SwiftData

/// AZW3/MOBI host wrapper around `FoliateSpikeView`.
struct FoliateContainerView: View {

    let bookURL: URL
    let fingerprintKey: String
    let readerToken: UUID?
    let settingsStore: ReaderSettingsStore?
    let coordinatorBox: FoliateCoordinatorBox?
    /// Bug #260: TTS state. The bottom chrome hides while TTS is active so it
    /// does not stack over `ReaderContainerView`'s `TTSControlBar`.
    var ttsService: TTSService?

    // `internal` so the `+Position` extension can build the PersistenceActor.
    @Environment(\.modelContext) var modelContext

    /// Mirrors the shared chrome-visibility toggle (`.readerContentTapped`).
    @State private var isChromeVisible = true

    // `internal` so the `+BottomChrome` extension can read/write.
    @State var readingProgress: Double = 0
    @State var chromeLeadingLabel: String = ""
    @State var chromeTrailingLabel: String = ""

    // Bug #265: cross-session position save/restore (see `+Position`).
    @State var positionController: FoliatePositionRestoreController?
    @State var didStartPositionRestore = false
    @State var positionRestoreTask: Task<Void, Never>?

    /// Bug #345: reading-session rows + ticking session-time label.
    @State var sessionLifecycle: ReaderLifecycleHelper?

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        observedCore
            .modifier(FoliateSessionLifecycleModifier(
                scenePhase: scenePhase,
                onSetup: { ensurePositionController(); ensureSessionLifecycle() },
                onTeardown: { handleHostTeardown() },
                onPhaseChange: { handleScenePhaseChange($0) }
            ))
    }

    private var observedCore: some View {
        ZStack {
            spikeWithWiring
            if isChromeVisible, (ttsService?.state ?? .idle) == .idle {
                VStack(spacing: 0) {
                    Spacer()
                    bottomChromeOverlay
                }
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .readerContentTapped)
        ) { _ in isChromeVisible.toggle() }
    }

    private var spikeWithWiring: some View {
        FoliateSpikeView(
            bookURL: bookURL,
            fingerprintKey: fingerprintKey,
            readerToken: readerToken,
            settingsStore: settingsStore,
            coordinatorBox: coordinatorBox
        )
        .onReceive(
            NotificationCenter.default.publisher(for: .foliateRelocated)
        ) { notification in
            guard let key = notification.userInfo?["fingerprintKey"] as? String,
                  key == fingerprintKey else { return }
            handleRelocated(notification.userInfo)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .foliateBookReadyTOC)
        ) { notification in relayTOC(notification) }
        .onReceive(
            NotificationCenter.default.publisher(for: .readerNavigateToLocator)
        ) { notification in relayNavigation(notification) }
        .onReceive(
            NotificationCenter.default.publisher(for: .readerPositionDidChange)
        ) { notification in handlePositionDidChange(notification) }
        .modifier(debugSeekModifier)
    }

    // Bug #267: DEBUG-only harness seek-fraction forwarding.
    private var debugSeekModifier: some ViewModifier {
        #if DEBUG
        return FoliateDebugSeekFractionObserver(fingerprintKey: fingerprintKey)
        #else
        return EmptyModifier()
        #endif
    }

    // MARK: - Event handlers

    private func handleRelocated(_ userInfo: [AnyHashable: Any]?) {
        sessionLifecycle?.updateTimeDisplays()
        // Bug #265: the FIRST relocate is the restore trigger (fires for every
        // book, after `readerAPI.init` has rendered).
        triggerPositionRestoreIfNeeded()
        updateBottomChrome(from: userInfo)
    }

    /// Bug #262: convert the parsed `book-ready` TOC and relay it up to
    /// `ReaderContainerView` so the Contents button lists chapters.
    private func relayTOC(_ notification: Notification) {
        guard let key = notification.userInfo?["fingerprintKey"] as? String,
              key == fingerprintKey,
              let items = notification.userInfo?["toc"] as? [FoliateTOCItem],
              !items.isEmpty,
              let fingerprint = DocumentFingerprint(canonicalKey: fingerprintKey)
        else { return }
        let entries = FoliateTOCConverter.convert(items, fingerprint: fingerprint)
        guard !entries.isEmpty else { return }
        NotificationCenter.default.post(
            name: .foliateTOCAvailable,
            object: nil,
            userInfo: ["entries": entries, "fingerprintKey": fingerprintKey]
        )
    }

    /// Bug #262: relay a shared TOC / Notes / Highlight row tap into AZW3/MOBI
    /// content navigation via `.foliateRequestSeekTarget`.
    private func relayNavigation(_ notification: Notification) {
        guard let locator = notification.object as? Locator,
              let target = FoliateNavSeek.navigationTarget(for: locator)
        else { return }
        NotificationCenter.default.post(
            name: .foliateRequestSeekTarget,
            object: nil,
            userInfo: ["target": target, "fingerprintKey": fingerprintKey]
        )
    }
}
#endif
