// Purpose: Task 0094 — keeps the screen awake while the reader is on screen,
// per the "Keep screen awake" setting. One modifier on ReaderContainerView so
// every format (EPUB, PDF) is covered.
//
// Interaction hooks: `.readerPositionDidChange` (page turn, scroll, restore),
// `.readerContentTapped`, `.readerNextPage` / `.readerPreviousPage`, TTS state.

import SwiftUI

struct ReaderKeepAwakeModifier: ViewModifier {
    let settingsStore: ReaderSettingsStore
    let isSpeaking: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller: KeepAwakeController?

    func body(content: Content) -> some View {
        content
            .onAppear {
                let store = settingsStore
                let c = KeepAwakeController(setting: { store.keepScreenAwake })
                controller = c
                c.setAppActive(scenePhase == .active)
                c.setSpeaking(isSpeaking)
                c.readerAppeared()
            }
            .onDisappear {
                controller?.readerDisappeared()
                controller = nil
            }
            .onChange(of: scenePhase) { _, phase in controller?.setAppActive(phase == .active) }
            .onChange(of: isSpeaking) { _, speaking in controller?.setSpeaking(speaking) }
            .onChange(of: settingsStore.keepScreenAwake) { _, _ in controller?.interaction() }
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
}
