// Purpose: Task 0077 — a small picture of the page the reader left, shown the
// moment the book is opened again while the live page is still loading.
//
// Key decisions:
// - One picture per book, keyed on everything that changes what the page
//   looks like (book, position, theme, font, size, line spacing, screen size
//   and size class). A picture whose key differs is never shown.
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

    /// Replaces the book's picture. Returns false when it could not be kept.
    @discardableResult
    func save(_ image: UIImage, key: OpenSnapshotKey) -> Bool {
        var quality: CGFloat = 0.7
        var data = image.jpegData(compressionQuality: quality)
        while let current = data, current.count > Self.maxBytes, quality > 0.2 {
            quality -= 0.1
            data = image.jpegData(compressionQuality: quality)
        }
        guard let data, data.count <= Self.maxBytes,
              let keyData = try? JSONEncoder().encode(key) else { return false }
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

    /// The picture, only if it was taken for exactly this key.
    func load(_ key: OpenSnapshotKey) -> UIImage? {
        guard let keyData = try? Data(contentsOf: keyURL(key.book)),
              let stored = try? JSONDecoder().decode(OpenSnapshotKey.self, from: keyData),
              stored == key,
              let data = try? Data(contentsOf: imageURL(key.book)) else { return nil }
        return UIImage(data: data, scale: CGFloat(key.scale))
    }

    /// Test seeding: start from no pictures.
    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    func remove(book: String) {
        try? FileManager.default.removeItem(at: imageURL(book))
        try? FileManager.default.removeItem(at: keyURL(book))
    }
}
#endif
