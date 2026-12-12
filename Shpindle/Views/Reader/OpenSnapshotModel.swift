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
    @ObservationIgnored var capture: (() -> (image: UIImage, size: CGSize)?)?
    /// True while the page has a text selection (its caret/handles would be in the picture).
    @ObservationIgnored var hasSelection: (() -> Bool)?
    /// Size the shown picture was made for (its key's width x height).
    @ObservationIgnored private var shownPixelSize: (width: Int, height: Int)?
    /// Called as the reader is about to leave the screen.
    @ObservationIgnored var leaving: (() -> Void)?
    @ObservationIgnored private var finished = false
    /// The key last written (or being written) this session.
    @ObservationIgnored private(set) var lastSavedKey: OpenSnapshotKey?
    @ObservationIgnored let store: OpenSnapshotStore
    /// The newest save; the next one waits for it.
    @ObservationIgnored private var saveTail: Task<Void, Never>?
    /// Replaces the store write (tests).
    @ObservationIgnored var saveImpl: (@Sendable (UIImage, OpenSnapshotKey) -> Void)?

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
        // A picture made for another size would be stretched: drop it.
        if image != nil, let shown = shownPixelSize,
           Int(newSize.width.rounded()) != shown.width || Int(newSize.height.rounded()) != shown.height {
            dismiss()
            return
        }
        resolve()
    }

    private func resolve() {
        guard !finished, image == nil, size.width > 0, size.height > 0,
              let key = makeKey?(size), let loaded = store.load(key) else { return }
        image = loaded
        shownPixelSize = (key.width, key.height)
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

    /// Stores a picture of the page now, if one may be taken. The picture is
    /// drawn on the main thread; encoding and writing happen off it. A picture
    /// whose size differs from the overlay's is never kept (it would be
    /// stretched), and an unchanged page is not saved twice.
    func captureNow(key: OpenSnapshotKey) {
        // A selection's handles would be baked in: keep the previous picture.
        guard key != lastSavedKey, hasSelection?() != true, let taken = capture?(),
              Int(taken.size.width.rounded()) == key.width,
              Int(taken.size.height.rounded()) == key.height else { return }
        lastSavedKey = key
        let save = saveImpl ?? { [store] image, key in store.save(image, key: key) }
        let image = taken.image
        let task = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        // Saves run one after another, oldest first, so the latest capture is
        // always the one left on disk (a same-key save cannot be told apart).
        // The order is kept per book across models: a reopened reader's save
        // must not race one still pending from the previous reader.
        saveTail = OpenSnapshotSaveChain.enqueue(book: key.book) {
            save(image, key)
            if task != .invalid {
                await MainActor.run { UIApplication.shared.endBackgroundTask(task) }
            }
        }
    }

    /// Returns once every save started so far has finished.
    func waitForSaves() async { await saveTail?.value }

    /// Highlights, notes or ink on the visible page changed in place: the stored
    /// picture is stale even though the key is the same, so the next capture runs.
    func contentChanged() {
        lastSavedKey = nil
    }

    /// Drops the closures that point back at the host.
    func detach() {
        leaving = nil
        capture = nil
        hasSelection = nil
    }
}

/// Runs a book's picture saves one after another, oldest first, whichever
/// reader model asked. Enqueued from the main actor, so the order is the order
/// of the captures.
@MainActor
enum OpenSnapshotSaveChain {
    private static var tails: [String: (id: Int, task: Task<Void, Never>)] = [:]
    private static var nextID = 0

    static func enqueue(book: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let previous = tails[book]?.task
        nextID += 1
        let id = nextID
        let task = Task.detached(priority: .utility) {
            await previous?.value
            await work()
            await MainActor.run { if tails[book]?.id == id { tails[book] = nil } }
        }
        tails[book] = (id, task)
        return task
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
