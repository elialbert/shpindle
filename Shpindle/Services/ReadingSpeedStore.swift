// Purpose: Task 0108 — device-local persistence of the reading speed: one
// value per book plus a global default that seeds books never read before.
// UserDefaults, not SwiftData and not synced (preference sync comes later).
// Task 0114: a book session blends into the global default once.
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

    /// Task 0114: the global default as a reading session found it. Every
    /// save in the session blends from this same base, so one session moves
    /// the global by one `globalAlpha` step (toward the book's latest speed)
    /// however many page turns it counts. Before, each turn blended again and
    /// one long session pulled the global all the way to that book.
    struct Session: Sendable {
        fileprivate let globalAtStart: StoredReadingSpeed?
    }

    func beginSession() -> Session {
        Session(globalAtStart: load(Self.globalKey))
    }

    /// Saves the book's speed and folds it into the global default, as a
    /// session of its own.
    func save(_ value: StoredReadingSpeed, forBook book: String) {
        save(value, forBook: book, session: beginSession())
    }

    /// Saves the book's speed and sets the global default to the session's
    /// starting value blended once with it.
    func save(_ value: StoredReadingSpeed, forBook book: String, session: Session) {
        guard value.charsPerMinute.isFinite,
              ReadingSpeedEstimator.speedRange.contains(value.charsPerMinute) else { return }
        write(value, key: bookKey(book))
        if let global = session.globalAtStart {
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
