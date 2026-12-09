// Purpose: Task 0077 — state of the last-page picture shown over the reader
// while the live page loads, and the view that shows it.
//
// Key decisions:
// - The picture is looked up only once the saved position and the reader's
//   size are both known, because both are part of its key.
// - It is shown at most once per reader. `dismiss()` (the page is up, or the
//   0058 fallback gave up waiting) ends it for good, so a later rotation
//   cover never brings back a stale picture.
// - The overlay is hidden from VoiceOver and ignores touches, so taps reach
//   the covered navigator exactly as before.
//
// @coordinates-with: OpenSnapshotStore.swift, ReadiumReaderCoordinator+Snapshot.swift,
//   ReadiumEPUBHost.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
@Observable
final class OpenSnapshotModel {
    private(set) var image: UIImage?
    /// Size of the area the picture covers (the key includes it).
    @ObservationIgnored private(set) var size: CGSize = .zero
    /// Builds the key for the saved position at a given size. Nil: no picture.
    @ObservationIgnored private var makeKey: ((CGSize) -> OpenSnapshotKey?)?
    /// Takes a picture of the page now; nil when it should not be kept.
    @ObservationIgnored var capture: (() -> UIImage?)?
    /// Called as the reader is about to leave the screen.
    @ObservationIgnored var leaving: (() -> Void)?
    @ObservationIgnored private var finished = false
    @ObservationIgnored let store: OpenSnapshotStore

    init(store: OpenSnapshotStore = .shared) {
        self.store = store
    }

    /// The position the reader is opening at.
    func prepare(makeKey: @escaping (CGSize) -> OpenSnapshotKey?) {
        guard !finished else { return }
        self.makeKey = makeKey
        resolve()
    }

    func updateSize(_ newSize: CGSize) {
        guard newSize != size else { return }
        size = newSize
        resolve()
    }

    private func resolve() {
        guard !finished, image == nil, size.width > 0, size.height > 0,
              let key = makeKey?(size), let loaded = store.load(key) else { return }
        image = loaded
        #if DEBUG
        ReaderOpenTrace.mark("snapshotShown")
        #endif
    }

    func dismiss() {
        guard !finished else { return }
        finished = true
        makeKey = nil
        guard image != nil else { return }
        #if DEBUG
        ReaderOpenTrace.mark("snapshotCleared")
        #endif
        withAnimation(.easeOut(duration: 0.18)) { image = nil }
    }

    /// Stores a picture of the page now, if one may be taken.
    func captureNow(key: OpenSnapshotKey) {
        guard let picture = capture?() else { return }
        store.save(picture, key: key)
    }
}

struct OpenSnapshotOverlay: View {
    let model: OpenSnapshotModel

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image = model.image {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .onAppear { model.updateSize(proxy.size) }
            .onChange(of: proxy.size) { _, newSize in model.updateSize(newSize) }
        }
        .background(WindowLeaveProbe { model.leaving?() })
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Fires just before the reader's views leave the window — the last moment the
/// page can still be drawn (SwiftUI's `onDisappear` comes after it).
private struct WindowLeaveProbe: UIViewRepresentable {
    let onLeave: () -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onLeave = onLeave
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) { view.onLeave = onLeave }

    final class ProbeView: UIView {
        var onLeave: (() -> Void)?
        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow == nil { onLeave?() }
            super.willMove(toWindow: newWindow)
        }
    }
}
#endif
