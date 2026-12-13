// Purpose: Remembers which book the reader is showing so a cold launch
// (after the app was killed or evicted) can reopen it instead of the library.
//
// Key decisions (task 0205):
// - The book is marked as soon as the reader appears, with `loading` set; the
//   reader clears `loading` once it has survived its load (a few seconds) or
//   when the app leaves the screen. A launch restores only a book whose open
//   survived, so a book that crashes while loading can't trap every launch in a
//   crash loop, while a jetsam kill right after opening still comes back.
// - Key and flag are one defaults value (a dictionary), written in one call, so
//   a kill never leaves half of it. A value of another shape is cleared; the
//   pre-0205 plain string reads as a survived open.
// - Decision logic is pure: `restorableBook(in:)` returns the book to open or
//   clears the flag and returns nil.

import Foundation

struct OpenBookRestore {
    static let defaultsKey = "openBookFingerprintKey"
    /// Launch argument that turns restore on under `--uitesting`
    /// (UI tests expect a library launch by default).
    static let enableLaunchArgument = "--restore-open-book"

    private static let keyField = "key"
    private static let loadingField = "loading"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether restore applies for these launch arguments. Off under
    /// `--uitesting` unless explicitly enabled; `--no-restore-open-book` always disables.
    static func isEnabled(arguments: [String]) -> Bool {
        if arguments.contains("--no-restore-open-book") { return false }
        if arguments.contains("--uitesting") {
            return arguments.contains(enableLaunchArgument)
        }
        return true
    }

    private var stored: (key: String, loading: Bool)? {
        switch defaults.object(forKey: Self.defaultsKey) {
        case nil:
            return nil
        case let legacy as String:
            return legacy.isEmpty ? nil : (legacy, false)
        case let value as [String: Any]:
            guard let key = value[Self.keyField] as? String, !key.isEmpty,
                  let loading = value[Self.loadingField] as? Bool else { return nil }
            return (key, loading)
        default:
            return nil
        }
    }

    /// The book the reader was showing, whether or not its open survived.
    var openBookKey: String? { stored?.key }

    /// Whether a launch now would reopen a book (before the library list is known).
    var isPending: Bool {
        guard let stored else { return false }
        return !stored.loading
    }

    /// The reader is showing `fingerprintKey` and has not yet survived its load.
    /// A reader appearing again for the book already marked keeps its mark, so
    /// a survived open stays survived.
    func markOpening(_ fingerprintKey: String) {
        guard stored?.key != fingerprintKey else { return }
        write(fingerprintKey, loading: true)
    }

    /// The launch is reopening `fingerprintKey`: it must survive its load again
    /// before another launch reopens it (crash-loop guard).
    func markRestoring(_ fingerprintKey: String) {
        write(fingerprintKey, loading: true)
    }

    /// The reader for `fingerprintKey` survived its load (or left the screen
    /// with it open). No-op when another book (or none) is marked.
    func markSurvived(_ fingerprintKey: String) {
        guard let stored, stored.key == fingerprintKey, stored.loading else { return }
        write(fingerprintKey, loading: false)
    }

    /// The app left the screen with a reader open: whatever book is marked has
    /// survived its load (a kill from here is iOS reclaiming memory, not a crash).
    func markOpenBookSurvived() {
        guard let stored, stored.loading else { return }
        write(stored.key, loading: false)
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    /// The book to reopen, or nil. Clears the flag when the open did not
    /// survive, the book is gone, its file is not on the device, or the stored
    /// value is damaged.
    func restorableBook(in books: [LibraryBookItem]) -> LibraryBookItem? {
        guard let stored, !stored.loading,
              let book = books.first(where: { $0.fingerprintKey == stored.key }), book.isReadable else {
            if defaults.object(forKey: Self.defaultsKey) != nil { clear() }
            return nil
        }
        return book
    }

    private func write(_ key: String, loading: Bool) {
        defaults.set([Self.keyField: key, Self.loadingField: loading], forKey: Self.defaultsKey)
    }
}
