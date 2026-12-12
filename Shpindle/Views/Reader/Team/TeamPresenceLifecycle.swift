// Purpose: Starts teammate polling while the reader is open and the app is
// active, stops it in the background or when the setting is turned off (task 0016).
//
// @coordinates-with: TeamPresenceController.swift

import SwiftUI

struct TeamPresenceLifecycle: ViewModifier {
    let controller: TeamPresenceController
    let fingerprint: DocumentFingerprint
    @Environment(\.shpindexSync) private var sync
    @Environment(\.persistenceActor) private var store
    @Environment(\.scenePhase) private var phase
    @AppStorage(TeamPresenceController.enabledKey) private var enabled = true

    func body(content: Content) -> some View {
        content
            .task(id: "\(phase == .active)-\(enabled)-\(sync?.libraryAccount?.tokenKey ?? "")") {
                guard phase == .active, enabled else { controller.setActive(false); return }
                await controller.attach(sync: sync, store: store, fingerprint: fingerprint)
                // The task is cancelled when phase/setting/account changes mid-lookup.
                guard !Task.isCancelled else { return }
                controller.setActive(true)
            }
            .onDisappear { controller.detach() }
    }
}
