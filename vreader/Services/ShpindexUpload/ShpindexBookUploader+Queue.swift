// Purpose: Queue-file, ownership and retry-policy helpers for
// `ShpindexBookUploader` (task 0029). Every helper runs on the main actor and
// finishes its load-edit-save without awaiting, so no queue state is held
// across a suspension.
//
// @coordinates-with: ShpindexBookUploader.swift, ShpindexUploadQueue.swift

import Foundation
import OSLog

extension ShpindexBookUploader {
    static let maxBackoff: Double = 300

    static func defaultQueue() -> ShpindexUploadQueueStore? {
        do {
            return ShpindexUploadQueueStore(directory: try ShpindexUploadQueueStore.defaultDirectory())
        } catch {
            logger.error("Upload queue unavailable: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    /// 1 s, 2 s, 4 s … capped at 5 min, with jitter; a server Retry-After wins when longer.
    func backoff(after attempts: Int, error: Error) -> TimeInterval {
        let exponential = min(Self.maxBackoff, pow(2, Double(max(0, attempts - 1)))) * jitter()
        guard case .retryAfter(_, let delay) = error as? ShpindexSyncError else { return exponential }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        return max(exponential, min(seconds, 3600))
    }

    /// The server only uses the name for display; keep it plain and short.
    static func filename(_ title: String) -> String {
        let cleaned = title.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !"/\\:".unicodeScalars.contains($0)
        }
        let base = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "book" : String(base.prefix(100))) + ".epub"
    }

    // MARK: - Queue file

    func nextDue(_ key: String, excluding tried: Set<String>) -> ShpindexUploadEntry? {
        let date = now()
        return load(key)?.entries.first {
            !$0.failed && !tried.contains($0.fingerprintKey) && ($0.notBefore ?? .distantPast) <= date
        }
    }

    func load(_ key: String) -> ShpindexUploadQueueState? {
        guard let queue else { return nil }
        do {
            return try queue.load(accountKey: key)
        } catch {
            Self.logger.error("Upload queue unreadable: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    func mutate(_ key: String, _ change: (inout ShpindexUploadQueueState) -> Void) {
        guard let queue, var state = load(key) else { return }
        change(&state)
        do {
            try queue.save(state, accountKey: key)
        } catch {
            Self.logger.error("Upload queue not saved: \(error.localizedDescription, privacy: .private)")
        }
        refreshCounts(key, state: state)
    }

    // MARK: - Ownership

    /// Gives every unowned book in `fingerprintKeys` to the account and returns the
    /// ones it owns, in order. Returns none when ownership cannot be read or saved,
    /// so a book is never uploaded without a durable owner.
    @discardableResult
    func claim(_ fingerprintKeys: [String], for key: String) -> [String] {
        guard let queue, !fingerprintKeys.isEmpty else { return [] }
        let owner = ShpindexUploadQueueStore.ownerID(key)
        do {
            var owners = try queue.loadOwners()
            var changed = false
            for fingerprintKey in fingerprintKeys where owners[fingerprintKey] == nil {
                owners[fingerprintKey] = owner
                changed = true
            }
            if changed { try queue.saveOwners(owners) }
            return fingerprintKeys.filter { owners[$0] == owner }
        } catch {
            Self.logger.error("Upload owners unavailable: \(error.localizedDescription, privacy: .private)")
            return []
        }
    }

    func owns(_ fingerprintKey: String, _ key: String) -> Bool {
        claim([fingerprintKey], for: key) == [fingerprintKey]
    }
}
