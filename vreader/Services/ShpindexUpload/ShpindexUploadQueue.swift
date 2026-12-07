// Purpose: Durable, per-account queue of phone-imported books waiting to be
// uploaded to Shpindex (task 0029). One JSON file per account, so queued work
// and resumable upload ids can only ever be resumed by the account that
// queued them (sync-protocol.md §10.2: upload sessions belong to the user).
//
// @coordinates-with: ShpindexBookUploader.swift

import CryptoKit
import Foundation

struct ShpindexUploadEntry: Codable, Equatable, Sendable {
    let fingerprintKey: String
    /// Server upload session id (`u-…`) once `POST /v1/uploads` started one.
    var uploadID: String?
    var attempts = 0
    /// Earliest time of the next attempt after a failure (backoff).
    var notBefore: Date?
    /// A permanent failure (e.g. `422 invalid_epub`): kept for the status count, never retried.
    var failed = false
}

struct ShpindexUploadQueueState: Codable, Equatable, Sendable {
    /// False until the account's sweep of local books without a server id has run.
    var backfilled = false
    var entries: [ShpindexUploadEntry] = []

    mutating func enqueue(_ fingerprintKey: String) {
        guard !entries.contains(where: { $0.fingerprintKey == fingerprintKey }) else { return }
        entries.append(.init(fingerprintKey: fingerprintKey))
    }

    mutating func update(_ fingerprintKey: String, _ change: (inout ShpindexUploadEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.fingerprintKey == fingerprintKey }) else { return }
        change(&entries[index])
    }

    mutating func remove(_ fingerprintKey: String) {
        entries.removeAll { $0.fingerprintKey == fingerprintKey }
    }
}

/// Reads and writes queue files under Application Support. Holds no tokens.
struct ShpindexUploadQueueStore: Sendable {
    let directory: URL

    static func defaultDirectory() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "ShpindexUploads", directoryHint: .isDirectory)
    }

    func load(accountKey: String) throws -> ShpindexUploadQueueState {
        let url = file(for: accountKey)
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        return try JSONDecoder().decode(ShpindexUploadQueueState.self, from: Data(contentsOf: url))
    }

    func save(_ state: ShpindexUploadQueueState, accountKey: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: file(for: accountKey), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func file(for accountKey: String) -> URL {
        let name = SHA256.hash(data: Data(accountKey.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(name).json")
    }
}
