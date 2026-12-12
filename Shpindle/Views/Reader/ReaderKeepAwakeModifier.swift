// Purpose: Task 0094 — keeps the screen awake while the reader is on screen,
// per the "Keep screen awake" setting. One modifier on ReaderContainerView so
// every format (EPUB, PDF) is covered.
//
// Interaction hooks: `.readerPositionDidChange` (page turn, scroll, restore),
// `.readerContentTapped`, `.readerNextPage` / `.readerPreviousPage`, TTS state.

import SwiftUI
import Combine

struct ReaderKeepAwakeModifier: ViewModifier {
    let settingsStore: ReaderSettingsStore
    let isSpeaking: Bool
    /// Changes whenever the user does something in the reader chrome (sheet
    /// presented/dismissed, chrome toggled). Any change counts as activity.
    var activitySignal: AnyHashable = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller: KeepAwakeController?

    func body(content: Content) -> some View {
        content
            .onAppear {
                // Double onAppear: reuse the existing controller (one token).
                let c = controller ?? KeepAwakeController(setting: { Self.currentSetting() })
                controller = c
                c.setAppActive(scenePhase == .active)
                c.setSpeaking(isSpeaking)
                c.readerAppeared()
            }
            .onDisappear {
                controller?.invalidate()
                controller = nil
            }
            .onChange(of: scenePhase) { _, phase in controller?.setAppActive(phase == .active) }
            .onChange(of: isSpeaking) { _, speaking in controller?.setSpeaking(speaking) }
            // The Settings screen writes the preference via @AppStorage, not through
            // this reader's store instance, so observe the defaults themselves.
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in
                controller?.refreshSetting()
            }
            .onChange(of: activitySignal) { _, _ in controller?.interaction() }
            .onReceive(Publishers.MergeMany(Self.selectionActivityNotifications.map {
                NotificationCenter.default.publisher(for: $0)
            })) { _ in
                controller?.interaction()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { _ in
                controller?.interaction()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerContentTapped)) { _ in
                controller?.interaction()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerNextPage)) { _ in
                controller?.interaction()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPreviousPage)) { _ in
                controller?.interaction()
            }
    }

    /// Selection / highlight events that count as reading activity. EPUB posts
    /// `.readerSelectionPopoverRequested`; PDF posts `.readerTextSelected`;
    /// both post `.readerHighlightTapped` for existing highlights.
    static let selectionActivityNotifications: [Notification.Name] = [
        .readerTextSelected, .readerSelectionPopoverRequested, .readerHighlightTapped,
    ]

    /// Reads the live preference (shared with SettingsView's @AppStorage).
    static func currentSetting(defaults: UserDefaults = .standard) -> KeepAwakeSetting {
        KeepAwakeSetting(rawValue: defaults.string(forKey: ReaderSettingsStore.keepScreenAwakeKey) ?? "") ?? .default
    }
}
