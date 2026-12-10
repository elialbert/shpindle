// Purpose: Task 0108 — device-local persistence of the reading speed: one
// value per book plus a global default that seeds books never read before.
// UserDefaults, not SwiftData and not synced (preference sync comes later).
//
// @coordinates-with: ReadingSpeedEstimator.swift, ReadingSpeedTracker.swift

import Foundation

struct ReadingSpeedStore {
    static let globalKey = "readerSpeed.global"
    static let bookKeyPrefix = "readerSpeed.book."
    /// Weight of the latest book value in the global default.
    static let globalAlpha = 0.1
    private static let maxKeyLength = 200

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func bookKey(_ book: String) -> String {
        Self.bookKeyPrefix + String(book.prefix(Self.maxKeyLength))
    }

    private func load(_ key: String) -> StoredReadingSpeed? {
        guard let data = defaults.data(forKey: key), data.count < 1_024,
              let value = try? JSONDecoder().decode(StoredReadingSpeed.self, from: data),
              value.charsPerMinute.isFinite,
              ReadingSpeedEstimator.speedRange.contains(value.charsPerMinute),
              value.samples >= 0 else { return nil }
        return value
    }

    private func write(_ value: StoredReadingSpeed, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// The book's own speed, else the global default, else nil.
    func seed(forBook book: String) -> StoredReadingSpeed? {
        load(bookKey(book)) ?? load(Self.globalKey)
    }

    /// Saves the book's speed and folds it into the global default.
    func save(_ value: StoredReadingSpeed, forBook book: String) {
        guard value.charsPerMinute.isFinite,
              ReadingSpeedEstimator.speedRange.contains(value.charsPerMinute) else { return }
        write(value, key: bookKey(book))
        if let global = load(Self.globalKey) {
            let blended = global.charsPerMinute * (1 - Self.globalAlpha)
                + value.charsPerMinute * Self.globalAlpha
            write(StoredReadingSpeed(
                charsPerMinute: blended, samples: max(global.samples, value.samples)),
                key: Self.globalKey)
        } else {
            write(value, key: Self.globalKey)
        }
    }
}
