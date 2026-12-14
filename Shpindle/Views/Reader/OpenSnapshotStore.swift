// Purpose: Task 0077 — a small picture of the page the reader left, shown the
// moment the book is opened again while the live page is still loading.
//
// Key decisions:
// - One picture per book, keyed on everything that changes what the page
//   looks like (book, position, theme, font, size, line spacing, screen size
//   and size class). Task 0214: only the fields that decide which text is
//   where must match (`mismatchedFields`); a picture taken at another screen
//   brightness step, text brightness, scale or size class shows the same page
//   and is used, re-dimmed when it was taken brighter than now (6 of the last
//   8 cold restores missed on the exact key and flashed a blank page).
// - The picture's place in the window is stored beside its key, so the launch
//   that restores the book can draw it in its very first frame, before the
//   reader exists (`OpenSnapshotRestorePicture`).
// - Lives in Caches (the system may drop it; a miss only costs the snapshot),
//   is removed with the book, and is kept under ~300 KB as JPEG.
//
// @coordinates-with: OpenSnapshotModel.swift, ReadiumReaderCoordinator+Snapshot.swift,
//   PersistenceActor+Library.swift (eviction)

#if canImport(UIKit)
import Foundation
import UIKit
import CryptoKit

/// Everything that decides whether a stored picture still matches the page.
struct OpenSnapshotKey: Codable, Equatable, Sendable {
    let book: String
    let href: String
    /// Progression within the chapter, in ten-thousandths.
    let progression: Int
    let theme: String
    let fontFamily: String
    let fontSize: Int
    let lineSpacing: Int
    let cjkSpacing: Bool
    let width: Int
    let height: Int
    let scale: Int
    /// 0 unspecified, 1 compact, 2 regular.
    let sizeClass: Int
    /// A custom background photo is on: the page is see-through then.
    let customBackground: Bool
    /// EPUB dark-theme text brightness offset, in hundredths.
    let textBrightness: Int
    /// Task 0152: the low-light dim factor in 5% steps (20 = undimmed). A picture
    /// taken in daylight is never shown at night (and vice versa).
    let lowLight: Int

    init(
        book: String, href: String, progression: Double, theme: String, fontFamily: String,
        fontSize: Double, lineSpacing: Double, cjkSpacing: Bool,
        size: CGSize, scale: CGFloat, sizeClass: Int, customBackground: Bool = false,
        textBrightnessOffset: Double = 0, lowLightFactor: Double = 1
    ) {
        self.book = book
        self.href = href
        self.progression = Int((min(max(progression, 0), 1) * 10_000).rounded())
        self.theme = theme
        self.fontFamily = fontFamily
        self.fontSize = Int((fontSize * 100).rounded())
        self.lineSpacing = Int((lineSpacing * 100).rounded())
        self.cjkSpacing = cjkSpacing
        self.width = Int(size.width.rounded())
        self.height = Int(size.height.rounded())
        self.scale = Int(scale.rounded())
        self.sizeClass = sizeClass
        self.customBackground = customBackground
        self.textBrightness = Int((textBrightnessOffset.isFinite ? textBrightnessOffset * 100 : 0).rounded())
        self.lowLight = Int(((lowLightFactor.isFinite ? min(1, max(0, lowLightFactor)) : 1) * 20).rounded())
    }

    /// Task 0214: names of the fields that decide which text is where, and so must
    /// match for a picture to be shown; empty when it may be shown. Names only, for
    /// the diagnostics log (never the book, chapter or text).
    func mismatchedFields(against stored: OpenSnapshotKey) -> [String] {
        var names: [String] = []
        func check(_ name: String, _ same: Bool) { if !same { names.append(name) } }
        check("book", book == stored.book)
        check("href", href == stored.href)
        check("progression", progression == stored.progression)
        check("theme", theme == stored.theme)
        check("fontFamily", fontFamily == stored.fontFamily)
        check("fontSize", fontSize == stored.fontSize)
        check("lineSpacing", lineSpacing == stored.lineSpacing)
        check("cjkSpacing", cjkSpacing == stored.cjkSpacing)
        check("width", width == stored.width)
        check("height", height == stored.height)
        check("customBackground", customBackground == stored.customBackground)
        return names
    }

    /// The differences a shown picture tolerates (for the same log line).
    func toleratedDifferences(from stored: OpenSnapshotKey) -> [String] {
        var names: [String] = []
        if lowLight != stored.lowLight { names.append("lowLight") }
        if textBrightness != stored.textBrightness { names.append("textBrightness") }
        if scale != stored.scale { names.append("scale") }
        if sizeClass != stored.sizeClass { names.append("sizeClass") }
        return names
    }

    /// Opacity of black drawn over a picture taken at `stored`'s low-light step so it
    /// shows at this one's. 0 when the picture is not brighter than the page is now: a
    /// darker picture is shown as it is (the live page fades in over it).
    /// The same page of the same book (whatever the look).
    func showsSamePlace(as other: OpenSnapshotKey) -> Bool {
        book == other.book && href == other.href && progression == other.progression
    }

    func redimOpacity(forPictureTakenAt stored: OpenSnapshotKey) -> Double {
        guard stored.lowLight > 0, lowLight < stored.lowLight else { return 0 }
        return 1 - Double(max(0, lowLight)) / Double(stored.lowLight)
    }
}

/// Where a picture was on screen: its origin in the window and the window's size.
struct OpenSnapshotPlacement: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let windowWidth: Int
    let windowHeight: Int

    init(origin: CGPoint, window: CGSize) {
        x = origin.x.isFinite ? Double(origin.x) : 0
        y = origin.y.isFinite ? Double(origin.y) : 0
        windowWidth = Int(window.width.rounded())
        windowHeight = Int(window.height.rounded())
    }

    func fits(window: CGSize) -> Bool {
        windowWidth == Int(window.width.rounded()) && windowHeight == Int(window.height.rounded())
    }

    /// An area of `size` at this origin lies inside the window (one point of slack).
    func holds(_ size: CGSize) -> Bool {
        x >= -1 && y >= -1 && x + Double(size.width) <= Double(windowWidth) + 1
            && y + Double(size.height) <= Double(windowHeight) + 1
    }
}

/// A stored picture with the key it was taken under.
struct OpenSnapshotPicture {
    let image: UIImage
    let key: OpenSnapshotKey
    let placement: OpenSnapshotPlacement?
}

/// What a lookup found.
enum OpenSnapshotLookup {
    /// A picture that may be shown, with the black to draw over it.
    case hit(OpenSnapshotPicture, redim: Double)
    /// A picture is stored, but these fields differ (names only).
    case miss(fields: [String])
    /// Nothing stored (or unreadable).
    case none
}

struct OpenSnapshotStore: Sendable {
    /// Largest file kept; the quality drops until the picture fits.
    static let maxBytes = 300_000

    let directory: URL

    static let shared = OpenSnapshotStore(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenSnapshots", isDirectory: true))

    private func name(for book: String) -> String {
        SHA256.hash(data: Data(book.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32).description
    }

    private func imageURL(_ book: String) -> URL { directory.appendingPathComponent(name(for: book) + ".jpg") }
    private func keyURL(_ book: String) -> URL { directory.appendingPathComponent(name(for: book) + ".json") }
    private func movedURL(_ book: String) -> URL { directory.appendingPathComponent(name(for: book) + ".moved") }

    /// What the `.json` beside the picture holds. Before task 0214 it held the bare
    /// key, which still loads (without a placement).
    private struct Record: Codable {
        let key: OpenSnapshotKey
        let placement: OpenSnapshotPlacement?
    }

    /// Replaces the book's picture. Returns false when it could not be kept.
    @discardableResult
    func save(_ image: UIImage, key: OpenSnapshotKey, placement: OpenSnapshotPlacement? = nil) -> Bool {
        var quality: CGFloat = 0.7
        var data = image.jpegData(compressionQuality: quality)
        while let current = data, current.count > Self.maxBytes, quality > 0.2 {
            quality -= 0.1
            data = image.jpegData(compressionQuality: quality)
        }
        guard let data, data.count <= Self.maxBytes,
              let keyData = try? JSONEncoder().encode(Record(key: key, placement: placement)) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Old key out, then the image, then the new key: a reader that
            // runs in between finds no key (no picture) and never a key beside
            // an image that belongs to another page.
            try? FileManager.default.removeItem(at: keyURL(key.book))
            try data.write(to: imageURL(key.book), options: .atomic)
            try keyData.write(to: keyURL(key.book), options: .atomic)
            return true
        } catch {
            remove(book: key.book)
            return false
        }
    }

    /// The picture, if it may be shown for this key (see `mismatchedFields`).
    func load(_ key: OpenSnapshotKey) -> UIImage? {
        if case .hit(let picture, _) = lookup(key) { return picture.image }
        return nil
    }

    func lookup(_ key: OpenSnapshotKey) -> OpenSnapshotLookup {
        guard let record = record(book: key.book) else { return .none }
        let fields = key.mismatchedFields(against: record.key)
        guard fields.isEmpty else { return .miss(fields: fields) }
        guard let picture = picture(record) else { return .none }
        return .hit(picture, redim: key.redimOpacity(forPictureTakenAt: record.key))
    }

    /// Task 0214: the book's picture whatever its key, for the launch that restores
    /// the book before its position is read. The caller checks what it can.
    func storedPicture(book: String) -> OpenSnapshotPicture? {
        record(book: book).flatMap(picture)
    }

    /// The key of the book's stored picture, without reading the picture.
    func storedKey(book: String) -> OpenSnapshotKey? {
        record(book: book)?.key
    }

    /// Review of #219: the reader has left the page the stored picture shows and no
    /// newer picture was saved (ink mode, a selection or a sheet skip the capture;
    /// the app may be killed in the foreground). A launch reads no position, so it
    /// must not show this picture. Cleared by the reader once a save of the page
    /// on screen has finished; a mark left behind only costs a plain cover.
    func setPageMoved(_ moved: Bool, book: String) {
        if moved {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: movedURL(book).path, contents: nil)
        } else {
            try? FileManager.default.removeItem(at: movedURL(book))
        }
    }

    func pageMoved(book: String) -> Bool {
        FileManager.default.fileExists(atPath: movedURL(book).path)
    }

    private func record(book: String) -> Record? {
        guard let data = try? Data(contentsOf: keyURL(book)), data.count < 16_384 else { return nil }
        if let record = try? JSONDecoder().decode(Record.self, from: data) { return record }
        return (try? JSONDecoder().decode(OpenSnapshotKey.self, from: data)).map { Record(key: $0, placement: nil) }
    }

    private func picture(_ record: Record) -> OpenSnapshotPicture? {
        guard let data = try? Data(contentsOf: imageURL(record.key.book)), data.count <= Self.maxBytes,
              let image = UIImage(data: data, scale: CGFloat(max(1, record.key.scale))) else { return nil }
        return OpenSnapshotPicture(image: image, key: record.key, placement: record.placement)
    }

    /// Test seeding: start from no pictures.
    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    func remove(book: String) {
        try? FileManager.default.removeItem(at: imageURL(book))
        try? FileManager.default.removeItem(at: keyURL(book))
        try? FileManager.default.removeItem(at: movedURL(book))
    }
}
#endif
