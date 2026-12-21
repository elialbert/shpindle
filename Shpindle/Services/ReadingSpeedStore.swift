// Purpose: Task 0108 — device-local persistence of the reading pace: one
// value per book plus the reader's global pace. UserDefaults, not SwiftData
// and not synced.
//
// Task 0243: the global value is no longer a 0.1 blend of book values once a
// session (0114); it is its own pace, fed with every accepted page over a
// longer window than a book's (see ReadingSpeedEstimator.Tuning). Keys and
// JSON are unchanged apart from an optional `spread`, so values written by
// 0108-0120 load as they are (their sample counts are capped at the window
// on load) and nobody loses their history.
//
// @coordinates-with: ReadingSpeedEstimator.swift, ReadingSpeedTracker.swift

import Foundation

struct ReadingSpeedStore {
    static let globalKey = "readerSpeed.global"
    static let bookKeyPrefix = "readerSpeed.book."
    private static let maxKeyLength = 200
    private static let maxValueBytes = 1_024

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func bookKey(_ book: String) -> String {
        Self.bookKeyPrefix + String(book.prefix(Self.maxKeyLength))
    }

    private func load(_ key: String) -> StoredReadingSpeed? {
        guard let data = defaults.data(forKey: key), data.count < Self.maxValueBytes,
              let value = try? JSONDecoder().decode(StoredReadingSpeed.self, from: data),
              Self.isPlausible(value) else { return nil }
        return value
    }

    private static func isPlausible(_ value: StoredReadingSpeed) -> Bool {
        value.charsPerMinute.isFinite && ReadingSpeedEstimator.speedRange.contains(value.charsPerMinute)
            && value.samples >= 0 && (value.spread.map { $0.isFinite && $0 > 0 } ?? true)
    }

    private func write(_ value: StoredReadingSpeed?, key: String) {
        guard let value, Self.isPlausible(value), let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// The reader's pace across books, if any.
    func global() -> StoredReadingSpeed? { load(Self.globalKey) }

    /// This book's own pace, if it has been read here.
    func book(_ book: String) -> StoredReadingSpeed? { load(bookKey(book)) }

    /// Saves both paces after a page. A nil or implausible value leaves the
    /// stored one alone.
    func save(global: StoredReadingSpeed?, book: StoredReadingSpeed?, forBook key: String) {
        write(book, key: bookKey(key))
        write(global, key: Self.globalKey)
    }
}
