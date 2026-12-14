// Purpose: Task 0214 — the cold-restore picture: stored with its place on
// screen, looked up at launch against what UserDefaults holds, handed once to
// the restoring book's reader, shown there before the saved position is read,
// and dropped at once if that position says it is another page.

import Testing
import UIKit
@testable import Shpindle

@Suite("Open snapshot — cold restore picture")
@MainActor
struct OpenSnapshotRestoreTests {
    private let size = CGSize(width: 200, height: 300)
    private let window = CGSize(width: 402, height: 874)

    private func makeStore() -> OpenSnapshotStore {
        OpenSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("snap-restore-\(UUID().uuidString)", isDirectory: true))
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "OpenSnapshotRestoreTests.\(UUID().uuidString)")!
    }

    private func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image {
            UIColor.orange.setFill()
            $0.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// The key the reader would build for the settings in `defaults`.
    private func key(
        _ defaults: UserDefaults, progression: Double = 0.5, size: CGSize? = nil, brightness: Double = 1
    ) -> OpenSnapshotKey {
        let base = OpenSnapshotKey(
            book: "book:1", href: "ch1.xhtml", progression: progression, theme: "", fontFamily: "",
            fontSize: 0, lineSpacing: 0, cjkSpacing: false, size: size ?? self.size, scale: 2, sizeClass: 1)
        return OpenSnapshotRestorePicture.launchKey(like: base, defaults: defaults, screenBrightness: brightness)
    }

    private func source(_ store: OpenSnapshotStore, _ defaults: UserDefaults, brightness: Double = 1) -> OpenSnapshotLaunchPicture {
        let source = OpenSnapshotLaunchPicture()
        source.prepareOnce(book: "book:1") {
            OpenSnapshotRestorePicture.lookUp(book: $0, store: store, defaults: defaults, screenBrightness: brightness)
        }
        return source
    }

    private func saved(_ defaults: UserDefaults, brightness: Double = 1) -> OpenSnapshotStore {
        let store = makeStore()
        #expect(store.save(image(), key: key(defaults, brightness: brightness),
                           placement: OpenSnapshotPlacement(origin: CGPoint(x: 0, y: 62), window: window)))
        return store
    }

    // MARK: - Store

    @Test func placementIsStoredBesideTheKey() throws {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let stored = try #require(store.storedPicture(book: "book:1"))
        #expect(stored.placement == OpenSnapshotPlacement(origin: CGPoint(x: 0, y: 62), window: window))
        #expect(stored.placement?.fits(window: window) == true)
        #expect(stored.placement?.fits(window: CGSize(width: window.height, height: window.width)) == false)
    }

    @Test func aPictureSavedBeforeThisTaskStillLoadsWithoutAPlacement() throws {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let json = try #require(FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "json" })
        try JSONEncoder().encode(key(defaults)).write(to: json)
        #expect(store.load(key(defaults)) != nil)
        #expect(try #require(store.storedPicture(book: "book:1")).placement == nil)
        #expect(source(store, defaults).picture == nil, "no placement: the launch cannot place it")
    }

    // MARK: - Launch lookup

    @Test func launchFindsThePictureWhenThemeAndTypographyMatch() throws {
        let defaults = makeDefaults()
        let picture = try #require(source(saved(defaults), defaults).picture)
        #expect(picture.book == "book:1")
        #expect(picture.redim == 0)
    }

    @Test func launchSkipsThePictureWhenTheThemeOrFontChanged() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        defaults.set(ReaderThemeV2.sepia.rawValue, forKey: ReaderSettingsStore.themeKey)
        #expect(source(store, defaults).picture == nil)

        let other = makeDefaults()
        let fontStore = saved(other)
        var typography = TypographySettings()
        typography.fontSize = 30
        other.set(try? JSONEncoder().encode(typography), forKey: ReaderSettingsStore.typographyKey)
        #expect(source(fontStore, other).picture == nil)
    }

    /// The default theme (Dark) dims with the screen: a picture taken at full
    /// brightness is re-dimmed for a launch at night, not skipped.
    @Test func launchAtNightRedimsADaylightPicture() throws {
        let defaults = makeDefaults()
        let picture = try #require(source(saved(defaults, brightness: 1), defaults, brightness: 0).picture)
        #expect(picture.redim >= 0.5)  // 0215: night step 10/20 = exactly half
    }

    @Test func thePictureIsLookedUpOnceAndReleased() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let source = source(store, defaults)
        #expect(source.picture != nil)
        source.prepareOnce(book: "book:1") { _ in nil }
        #expect(source.picture != nil, "a second look-up is ignored")
        source.release()
        #expect(source.picture == nil)
        #expect(source.take(book: "book:1") == nil)
    }

    // MARK: - Reader

    @Test func readerShowsThePictureBeforeThePositionAndKeepsItWhenItMatches() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let source = source(store, defaults)
        let model = OpenSnapshotModel(store: store)
        model.updateSize(size)
        model.adoptRestorePicture(book: "book:1", from: source)
        #expect(model.image != nil, "shown before the saved position is read")
        #expect(source.take(book: "book:1") == nil, "handed over once")
        model.prepare { [self] size in key(defaults, size: size) }
        #expect(model.image != nil, "same page: kept until the reveal")
        model.dismiss()
        #expect(model.image == nil)
    }

    @Test func readerDropsThePictureAtOnceWhenTheSavedPositionIsAnotherPage() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let model = OpenSnapshotModel(store: store)
        model.updateSize(size)
        model.adoptRestorePicture(book: "book:1", from: source(store, defaults))
        #expect(model.image != nil)
        model.prepare { [self] size in key(defaults, progression: 0.6, size: size) }
        #expect(model.image == nil)
    }

    @Test func readerDropsThePictureWhenThereIsNoSavedPosition() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let model = OpenSnapshotModel(store: store)
        model.updateSize(size)
        model.adoptRestorePicture(book: "book:1", from: source(store, defaults))
        model.noSavedPosition()
        #expect(model.image == nil)
        // A position that turns up later never brings it back.
        model.prepare { [self] size in key(defaults, size: size) }
        #expect(model.image == nil)
    }

    @Test func noSavedPositionBeforeTheOverlayAppearsKeepsThePictureAway() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let model = OpenSnapshotModel(store: store)
        model.noSavedPosition()
        model.updateSize(size)
        model.adoptRestorePicture(book: "book:1", from: source(store, defaults))
        #expect(model.image == nil)
    }

    /// Seen on a cold restore: the overlay's first layout is a 20x20 placeholder.
    /// A lookup at that size must not cost the launch's picture.
    @Test func aPlaceholderSizeFirstStillShowsThePictureAtTheRealSize() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let placeholder = CGSize(width: 20, height: 20)

        let positionFirst = OpenSnapshotModel(store: store)
        positionFirst.updateSize(placeholder)
        positionFirst.adoptRestorePicture(book: "book:1", from: source(store, defaults))
        positionFirst.prepare { [self] size in key(defaults, size: size) }
        #expect(positionFirst.image == nil)
        positionFirst.updateSize(size)
        #expect(positionFirst.image != nil)

        let sizeFirst = OpenSnapshotModel(store: store)
        sizeFirst.updateSize(placeholder)
        sizeFirst.adoptRestorePicture(book: "book:1", from: source(store, defaults))
        sizeFirst.updateSize(size)
        #expect(sizeFirst.image != nil, "the launch's picture, before the position")
    }

    /// A capture while the reader slides out would store an off-screen place.
    @Test func aPlaceOutsideTheWindowIsNotStored() async throws {
        let defaults = makeDefaults()
        for (origin, kept) in [(CGPoint(x: 0, y: 62), true), (CGPoint(x: 300, y: 62), false)] {
            let store = makeStore()
            let model = OpenSnapshotModel(store: store)
            model.capture = { [self] in (image(), size) }
            model.updatePlacement(origin: origin, window: window)
            model.captureNow(key: key(defaults))
            await model.waitForSaves()
            let stored = try #require(store.storedPicture(book: "book:1"))
            #expect((stored.placement != nil) == kept, "origin \(origin)")
        }
    }

    // MARK: - Page left since the picture (review of #219)

    /// Ink mode, a selection or a sheet skip the capture while the position still
    /// saves: a launch must not show the page the reader has left.
    @Test func aPageLeftWithoutANewPictureIsNotShownAtLaunch() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let model = OpenSnapshotModel(store: store)
        model.pageShown(key(defaults))
        #expect(source(store, defaults).picture != nil, "still on the pictured page")

        model.pageShown(key(defaults, progression: 0.6))
        model.hasSelection = { true }
        model.captureNow(key: key(defaults, progression: 0.6))  // skipped: the old picture stays
        #expect(store.storedKey(book: "book:1")?.showsSamePlace(as: key(defaults)) == true)
        #expect(source(store, defaults).picture == nil, "the old page at launch")

        model.pageShown(key(defaults))
        #expect(source(store, defaults).picture != nil, "back on the pictured page")
    }

    @Test func aNewPictureOfThePageOnScreenIsShownAgain() async throws {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let model = OpenSnapshotModel(store: store)
        model.capture = { [self] in (image(), size) }
        model.updatePlacement(origin: CGPoint(x: 0, y: 62), window: window)
        let next = key(defaults, progression: 0.6)
        model.pageShown(next)
        #expect(source(store, defaults).picture == nil)

        model.captureNow(key: next)
        await model.waitForSaves()
        let picture = try #require(source(store, defaults).picture)
        #expect(picture.key.showsSamePlace(as: next))

        model.pageShown(key(defaults, progression: 0.7))
        #expect(source(store, defaults).picture == nil, "moved on after that save")
    }

    /// A closed reader's save that lands late must not clear a mark a reopened
    /// reader of the book has set since.
    @Test func aClosedReadersLateSaveLeavesTheMarkAlone() async {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let closing = OpenSnapshotModel(store: store)
        closing.capture = { [self] in (image(), size) }
        closing.updatePlacement(origin: CGPoint(x: 0, y: 62), window: window)
        closing.pageShown(key(defaults, progression: 0.6))
        closing.captureNow(key: key(defaults, progression: 0.6))
        closing.detach()

        let reopened = OpenSnapshotModel(store: store)
        reopened.pageShown(key(defaults, progression: 0.7))
        await closing.waitForSaves()
        #expect(store.pageMoved(book: "book:1"))
        #expect(source(store, defaults).picture == nil)
    }

    @Test func readerOfAnotherSizeOrBookNeverShowsIt() {
        let defaults = makeDefaults()
        let store = saved(defaults)
        let source = source(store, defaults)
        let rotated = OpenSnapshotModel(store: store)
        rotated.updateSize(CGSize(width: size.height, height: size.width))
        rotated.adoptRestorePicture(book: "book:1", from: source)
        #expect(rotated.image == nil)

        let other = OpenSnapshotModel(store: store)
        other.updateSize(size)
        #expect(source.take(book: "book:2") == nil)
        other.adoptRestorePicture(book: "book:2", from: source)
        #expect(other.image == nil)
    }
}
