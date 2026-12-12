// Purpose: Local-only "recent searches" per book. Stored in UserDefaults
// (never synced; losing it is harmless).
//
// Key decisions:
// - Keyed by the book's DocumentFingerprint.canonicalKey (stable per book).
// - Trim, ignore empty, case-insensitive de-dupe (moved to the top), newest 10.
// - Stored query is bounded in length (untrusted-size rule).
//
// @coordinates-with: SearchViewModel.swift, SearchView.swift

import Foundation

struct SearchHistoryStore {
    static let maxEntries = 10
    static let maxQueryLength = 200

    private let defaults: UserDefaults
    private let bookKey: String

    init(defaults: UserDefaults = .standard, bookKey: String) {
        self.defaults = defaults
        self.bookKey = bookKey
    }

    private var storageKey: String { "searchHistory.v1.\(bookKey)" }

    /// Newest first.
    func entries() -> [String] {
        (defaults.stringArray(forKey: storageKey) ?? []).prefix(Self.maxEntries).map { $0 }
    }

    func record(_ query: String) {
        var trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.count > Self.maxQueryLength { trimmed = String(trimmed.prefix(Self.maxQueryLength)) }
        var list = entries().filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        defaults.set(Array(list.prefix(Self.maxEntries)), forKey: storageKey)
    }

    func remove(_ query: String) {
        let list = entries().filter { $0.caseInsensitiveCompare(query) != .orderedSame }
        defaults.set(list, forKey: storageKey)
    }

    func clear() {
        defaults.removeObject(forKey: storageKey)
    }
}
