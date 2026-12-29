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
// - Task 0214: on a cold launch that restores the book, the picture the
//   library's restore cover drew in the app's first frame is handed over
//   (`OpenSnapshotRestorePicture`) and shown from the reader's first frame,
//   before the saved position is read. Once it is, the picture stays only if
//   its key still matches; otherwise it goes at once. A stored picture that
//   does not match is logged once, naming the differing fields.
//
// @coordinates-with: OpenSnapshotStore.swift, ReadiumReaderCoordinator+Snapshot.swift,
//   ReadiumEPUBHost.swift

#if canImport(UIKit)
import SwiftUI
import UIKit
import os

@MainActor
@Observable
final class OpenSnapshotModel {
    static let log = TailLogger(subsystem: "com.elialbert.shpindle", category: "snapshot")

    private(set) var image: UIImage?
    /// Black over the picture: it was taken at a brighter low-light step (task 0214).
    private(set) var dimOpacity: Double = 0
    /// Size of the area the picture covers (the key includes it).
    @ObservationIgnored private(set) var size: CGSize = .zero
    /// Where that area is in the window, and the window's size (stored with a capture).
    @ObservationIgnored private(set) var placement: OpenSnapshotPlacement?
    /// Task 0214: the launch's restore picture, shown before the position is known.
    @ObservationIgnored private var restorePicture: OpenSnapshotRestorePicture?
    /// The shown picture is the restore picture and its key is not checked yet.
    @ObservationIgnored private var showingUnverified = false
    /// Key of the picture on screen.
    @ObservationIgnored private var shownKey: OpenSnapshotKey?
    @ObservationIgnored private var loggedMiss = false
    /// The fields of the last lookup that missed, until a picture is shown.
    @ObservationIgnored private var lastMiss: [String]?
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
    /// Review of #219: the page on screen, the place the stored picture shows
    /// (outer nil: not read yet), and what the store was last told.
    @ObservationIgnored private var pageOnScreen: OpenSnapshotKey?
    @ObservationIgnored private var storedPlace: OpenSnapshotKey??
    @ObservationIgnored private var markedMoved: Bool?
    @ObservationIgnored private var detached = false

    init(store: OpenSnapshotStore = .shared) {
        self.store = store
    }

    /// The position the reader is opening at.
    func prepare(makeKey: @escaping (CGSize) -> OpenSnapshotKey?) {
        guard !finished else { return }
        self.makeKey = makeKey
        resolve()
    }

    /// Task 0214: the reader opens with no saved position to check a picture
    /// against (a first open, or a position from the old engine): none is shown.
    func noSavedPosition() {
        guard !finished else { return }
        drop(reason: "no saved position")
        restorePicture = nil
    }

    /// Task 0214: takes the launch's restore picture if it is this book's.
    func adoptRestorePicture(book: String, from source: OpenSnapshotLaunchPicture = .shared) {
        guard !finished, restorePicture == nil, image == nil,
              let picture = source.take(book: book) else { return }
        restorePicture = picture
        resolve()
    }

    /// Review of #219: the reader is on this page (every relocate). When it is not
    /// the page the stored picture shows, the store is told, so a launch, which
    /// cannot read the position, does not show an older page.
    func pageShown(_ key: OpenSnapshotKey) {
        pageOnScreen = key
        updatePageMoved()
    }

    private func updatePageMoved() {
        guard let page = pageOnScreen else { return }
        if storedPlace == nil { storedPlace = .some(store.storedKey(book: page.book)) }
        let moved = storedPlace??.showsSamePlace(as: page) == false
        guard moved != markedMoved else { return }
        markedMoved = moved
        store.setPageMoved(moved, book: page.book)
    }

    /// A save finished: the stored picture now shows `key`, or, if it failed,
    /// whatever is on disk is read again. A closed reader's late save leaves the
    /// mark alone: a reopened reader of the book may have set it since.
    private func pictureSaved(_ key: OpenSnapshotKey, saved: Bool) {
        guard !detached else { return }
        storedPlace = saved ? .some(key) : nil
        markedMoved = nil
        updatePageMoved()
    }

    /// The area's place on screen, read by the overlay.
    func updatePlacement(origin: CGPoint, window: CGSize) {
        placement = OpenSnapshotPlacement(origin: origin, window: window)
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
        guard !finished, size.width > 0, size.height > 0 else { return }
        let key = makeKey?(size)
        if image != nil {
            if showingUnverified, let key { verifyRestorePicture(against: key) }
            return
        }
        guard let key else {
            // Before the position is read: only the launch's picture, at its size.
            if let picture = restorePicture, picture.key.width == Int(size.width.rounded()),
               picture.key.height == Int(size.height.rounded()) {
                show(picture.image, key: picture.key, dim: picture.redim)
                showingUnverified = true
            }
            return
        }
        switch store.lookup(key) {
        case .hit(let picture, let redim):
            show(picture.image, key: key, dim: redim)
            logTolerated(key, stored: picture.key)
        case .miss(let fields):
            // Not final: the overlay's first layouts have placeholder sizes (20x20
            // seen on a cold restore). Logged once the reader is done looking.
            lastMiss = fields
            return
        case .none:
            break
        }
        restorePicture = nil
    }

    private func show(_ picture: UIImage, key: OpenSnapshotKey, dim: Double) {
        image = picture
        dimOpacity = dim
        shownKey = key
        lastMiss = nil
        shownPixelSize = (key.width, key.height)
        OpenRestoreTimeline.readerPictureShown()
        #if DEBUG
        ReaderOpenTrace.mark("snapshotShown")
        #endif
    }

    /// The saved position is known: the launch's picture stays only if it was
    /// taken for this page.
    private func verifyRestorePicture(against key: OpenSnapshotKey) {
        showingUnverified = false
        guard let stored = shownKey ?? restorePicture?.key else { return }
        restorePicture = nil
        let fields = key.mismatchedFields(against: stored)
        guard fields.isEmpty else {
            logMiss(fields)
            drop(reason: "key")
            return
        }
        dimOpacity = key.redimOpacity(forPictureTakenAt: stored)
        logTolerated(key, stored: stored)
    }

    /// Removes a picture that must not be shown, at once (no fade: it is not this page).
    private func drop(reason: StaticString) {
        showingUnverified = false
        finished = true
        makeKey = nil
        if let lastMiss { logMiss(lastMiss) }
        guard image != nil else { return }
        image = nil
        Self.log.notice("snapshot dropped: \(String(describing: reason), privacy: .public)")
        #if DEBUG
        ReaderOpenTrace.mark("snapshotDropped")
        #endif
    }

    private func logMiss(_ fields: [String]) {
        guard !loggedMiss else { return }
        loggedMiss = true
        Self.log.notice("snapshot miss: \(fields.joined(separator: ","), privacy: .public)")
    }

    private func logTolerated(_ key: OpenSnapshotKey, stored: OpenSnapshotKey) {
        let tolerated = key.toleratedDifferences(from: stored)
        guard !tolerated.isEmpty else { return }
        Self.log.notice("snapshot shown despite: \(tolerated.joined(separator: ","), privacy: .public)")
    }

    func dismiss() {
        guard !finished else { return }
        finished = true
        makeKey = nil
        if image == nil, let lastMiss { logMiss(lastMiss) }
        restorePicture = nil
        showingUnverified = false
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
        // A place taken mid-transition (the reader sliding out) is not where the page sits.
        let placement = self.placement.flatMap {
            $0.holds(CGSize(width: key.width, height: key.height)) ? $0 : nil
        }
        let save: @Sendable (UIImage, OpenSnapshotKey) -> Bool
        if let impl = saveImpl {
            save = { @Sendable image, key in impl(image, key); return true }
        } else {
            save = { [store] image, key in store.save(image, key: key, placement: placement) }
        }
        let image = taken.image
        let task = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        // Saves run one after another, oldest first, so the latest capture is
        // always the one left on disk (a same-key save cannot be told apart).
        // The order is kept per book across models: a reopened reader's save
        // must not race one still pending from the previous reader.
        saveTail = OpenSnapshotSaveChain.enqueue(book: key.book) { [weak self] in
            let saved = save(image, key)
            await self?.pictureSaved(key, saved: saved)
            #if DEBUG
            // Task 0214: a relaunch test kills the app only after this.
            await MainActor.run { ReaderRenderRecorder.snapshotSaved() }
            #endif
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
        detached = true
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
    /// The book being opened, for the launch's restore picture (task 0214).
    var book: String?

    /// The key window's size: the picture's placement is only valid in a window of it.
    static var windowSize: CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        return window?.bounds.size ?? .zero
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image = model.image {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .overlay { Color.black.opacity(model.dimOpacity) }
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .onAppear {
                model.updatePlacement(origin: proxy.frame(in: .global).origin, window: Self.windowSize)
                model.updateSize(proxy.size)
                if let book { model.adoptRestorePicture(book: book) }
            }
            .onChange(of: proxy.size) { _, newSize in
                model.updatePlacement(origin: proxy.frame(in: .global).origin, window: Self.windowSize)
                model.updateSize(newSize)
            }
            .onChange(of: proxy.frame(in: .global).origin) { _, origin in
                model.updatePlacement(origin: origin, window: Self.windowSize)
            }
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
