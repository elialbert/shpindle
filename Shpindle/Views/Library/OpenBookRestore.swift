// Purpose: Remembers which book the reader is showing so a cold launch
// (after the app was killed or evicted) can reopen it instead of the library.
//
// Decision logic is pure: `restorableBook(in:)` returns the book to open or
// clears the flag and returns nil.

import Foundation

struct OpenBookRestore {
    static let defaultsKey = "openBookFingerprintKey"
    /// Launch argument that turns restore on under `--uitesting`
    /// (UI tests expect a library launch by default).
    static let enableLaunchArgument = "--restore-open-book"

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

    var openBookKey: String? {
        guard let key = defaults.string(forKey: Self.defaultsKey), !key.isEmpty else { return nil }
        return key
    }

    func markOpen(_ fingerprintKey: String) {
        defaults.set(fingerprintKey, forKey: Self.defaultsKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    /// The book to reopen, or nil. Clears the flag when the book is gone
    /// or its file is not on the device.
    func restorableBook(in books: [LibraryBookItem]) -> LibraryBookItem? {
        guard let key = openBookKey else { return nil }
        guard let book = books.first(where: { $0.fingerprintKey == key }), book.isReadable else {
            clear()
            return nil
        }
        return book
    }
}
