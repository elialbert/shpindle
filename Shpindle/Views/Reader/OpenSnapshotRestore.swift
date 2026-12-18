// Purpose: Task 0214 — a cold launch that restores straight into a book shows
// the picture of the page that was left in its very first frame, and keeps it
// up until the live page fades in. Before this the first frame was a plain
// theme-coloured cover, so the user saw iOS's own saved picture of the page,
// then blank, then the page ~340 ms later.
//
// Key decisions:
// - The library's restore cover draws the picture (it exists before the
//   reader does), at the place in the window the reader's overlay had when
//   the picture was taken. The reader's overlay then takes the same picture
//   from `OpenSnapshotRestorePicture` in its first frame, before the saved
//   position is read, and checks it against the real key once it is.
// - At launch only what is in UserDefaults can be checked (theme, typography),
//   plus the store's mark that the reader left the pictured page without a new
//   picture (review of #219); the position and size are checked by the reader.
// - `OpenRestoreTimeline` logs when the cover came up and when the page was
//   revealed, relative to the first frame, under the `snapshot` category (no
//   book or text in it), and adds both to the restore's performance sample.
//
// @coordinates-with: OpenSnapshotModel.swift, OpenSnapshotStore.swift,
//   LibraryRestoreCover.swift, ReadiumReaderCoordinator+Restore.swift

#if canImport(UIKit)
import Foundation
import QuartzCore
import UIKit

/// The stored picture of the book a launch restores, handed from the library's
/// restore cover to that book's reader.
@MainActor
struct OpenSnapshotRestorePicture {
    let book: String
    let image: UIImage
    let key: OpenSnapshotKey
    let placement: OpenSnapshotPlacement
    /// Black over the picture so it shows at the current low-light step.
    let redim: Double

    /// Looks up the picture for the book the launch restores. nil (and a log line
    /// naming why) when it must not be shown.
    static func lookUp(
        book: String?, store: OpenSnapshotStore = .shared, defaults: UserDefaults = .standard,
        perBookBaseURL: URL? = nil,
        screenBrightness: Double = ScreenBrightness.shared.level
    ) -> OpenSnapshotRestorePicture? {
        guard let book else { return nil }
        guard let stored = store.storedPicture(book: book) else {
            OpenSnapshotModel.log.notice("restore cover: no picture stored")
            return nil
        }
        guard let placement = stored.placement else {
            OpenSnapshotModel.log.notice("restore cover: picture has no placement")
            return nil
        }
        // The launch cannot read the saved position; the reader marks a picture it
        // has moved away from (review of #219).
        guard !store.pageMoved(book: book) else {
            OpenSnapshotModel.log.notice("restore cover: the page moved since the picture")
            return nil
        }
        // Task 0231: a book with its own display settings was pictured with
        // them, not with the global defaults.
        let perBook = PerBookSettingsStore.settings(
            for: book, baseURL: perBookBaseURL ?? ReaderContainerView.perBookSettingsBaseURL)
        let expected = launchKey(
            like: stored.key, defaults: defaults, perBook: perBook, screenBrightness: screenBrightness)
        let fields = expected.mismatchedFields(against: stored.key)
        guard fields.isEmpty else {
            OpenSnapshotModel.log.notice("restore cover: snapshot miss: \(fields.joined(separator: ","), privacy: .public)")
            return nil
        }
        return OpenSnapshotRestorePicture(
            book: book, image: stored.image, key: stored.key, placement: placement,
            redim: expected.redimOpacity(forPictureTakenAt: stored.key))
    }

    /// The stored key with what the launch knows put in: the reader's theme and
    /// typography as saved (the book's own display settings over the global
    /// ones, as `ReaderSettingsStore.applyResolvedSettings` lays them), and the
    /// low-light step now. Position, size, scale and size class are the stored
    /// ones (the reader checks those).
    static func launchKey(
        like stored: OpenSnapshotKey, defaults: UserDefaults, perBook: PerBookSettingsOverride? = nil,
        screenBrightness: Double
    ) -> OpenSnapshotKey {
        var theme = ReaderThemeV2(legacyOrNew: defaults.string(forKey: ReaderSettingsStore.themeKey))
        var typography = TypographySettings()
        if let data = defaults.data(forKey: ReaderSettingsStore.typographyKey), data.count < 4_096,
           let saved = try? JSONDecoder().decode(TypographySettings.self, from: data) {
            typography = saved
        }
        if let perBook, perBook.hasDisplayOverride {
            if let bookTheme = ReaderThemeV2(recognized: perBook.themeName) { theme = bookTheme }
            if let size = perBook.fontSize { typography.fontSize = size }
            if let spacing = perBook.lineSpacing { typography.lineSpacing = spacing }
            if let name = perBook.fontName, let family = ReaderFontFamily(rawValue: name) {
                typography.fontFamily = family
            }
            if let letterSpacing = perBook.letterSpacing { typography.cjkSpacing = letterSpacing > 0 }
        }
        return OpenSnapshotKey(
            book: stored.book, href: stored.href, progression: Double(stored.progression) / 10_000,
            theme: theme.rawValue, fontFamily: String(describing: typography.fontFamily),
            fontSize: Double(typography.fontSize), lineSpacing: Double(typography.lineSpacing),
            cjkSpacing: typography.cjkSpacing,
            size: CGSize(width: stored.width, height: stored.height), scale: CGFloat(stored.scale),
            sizeClass: stored.sizeClass, customBackground: stored.customBackground,
            textBrightnessOffset: Double(stored.textBrightness) / 100,
            lowLightFactor: LowLight.factor(isActive: theme.supportsLowLight, screenBrightness: screenBrightness))
    }

}

/// Task 0214: the launch's restore picture, held for the library's restore cover
/// (observed) and once for the book's reader. Released when the page is revealed
/// or the restore ends, so the decoded picture does not stay for the session.
@MainActor
@Observable
final class OpenSnapshotLaunchPicture {
    static let shared = OpenSnapshotLaunchPicture()

    /// What the restore cover draws.
    private(set) var picture: OpenSnapshotRestorePicture?
    @ObservationIgnored private var forReader: OpenSnapshotRestorePicture?
    @ObservationIgnored private var lookedUp = false

    /// Once per process, before the first frame: the picture for `book`.
    func prepareOnce(book: String?, lookUp: (String?) -> OpenSnapshotRestorePicture? = { OpenSnapshotRestorePicture.lookUp(book: $0) }) {
        guard !lookedUp else { return }
        lookedUp = true
        picture = lookUp(book)
        forReader = picture
    }

    func take(book: String) -> OpenSnapshotRestorePicture? {
        guard let held = forReader, held.book == book else { return nil }
        forReader = nil
        return held
    }

    /// The page is up, or the restore is over: nothing draws the picture any more.
    func release() {
        picture = nil
        forReader = nil
    }
}

/// Task 0214: when a cold restore showed its cover, its picture in the reader,
/// and the live page, relative to the first frame.
@MainActor
enum OpenRestoreTimeline {
    private static var firstFrame: CFTimeInterval?
    private static var coverHadPicture = false
    private static var readerPictureAt: CFTimeInterval?

    /// The library's restore cover is in the app's first frame.
    static func coverShown(picture: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        guard firstFrame == nil else { return }
        firstFrame = now
        coverHadPicture = picture
        readerPictureAt = nil
        let launch = ReaderPerformance.launchStarted.map { String(format: "%.0f", (now - $0) * 1000) } ?? "?"
        OpenSnapshotModel.log.notice(
            "restore cover shown: \(picture ? "picture" : "plain", privacy: .public) at first frame (+\(launch, privacy: .public) ms after launch)")
    }

    /// The reader's overlay put the picture up.
    static func readerPictureShown(now: CFTimeInterval = CACurrentMediaTime()) {
        guard firstFrame != nil, readerPictureAt == nil else { return }
        readerPictureAt = now
    }

    /// The restored page is revealed: one line with the marks, and the same
    /// numbers on the restore's performance sample. Ends the timeline.
    static func revealed(now: CFTimeInterval = CACurrentMediaTime()) {
        guard let first = firstFrame else { return }
        let reveal = (now - first) * 1000
        let picture = readerPictureAt.map { ($0 - first) * 1000 }
        OpenSnapshotModel.log.notice("""
            restore reveal: cover=\(coverHadPicture ? "picture" : "plain", privacy: .public) +0 ms, \
            reader picture \(picture.map { String(format: "+%.0f ms", $0) } ?? "none", privacy: .public), \
            reveal +\(String(format: "%.0f", reveal), privacy: .public) ms after the first frame
            """)
        let trace = ReaderOpenTrace.performance
        trace?.metric("restoreFirstFrameToReveal", ms: reveal)
        trace?.metric("restoreFirstFrameToReaderPicture", ms: picture)
        trace?.metric("restoreCoverHadPicture", ms: coverHadPicture ? 1 : 0)
        reset()
        OpenSnapshotLaunchPicture.shared.release()
    }

    static func reset() {
        firstFrame = nil
        readerPictureAt = nil
        coverHadPicture = false
    }

    #if DEBUG
    static var isRunningForTests: Bool { firstFrame != nil }
    #endif
}
#endif
