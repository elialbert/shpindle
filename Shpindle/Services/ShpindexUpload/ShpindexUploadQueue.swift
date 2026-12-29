// Purpose: Durable, per-account queue of phone-imported books waiting to be
// uploaded to Shpindex (task 0029). One JSON file per account, so queued work
// and resumable upload ids can only ever be resumed by the account that
// queued them (sync-protocol.md §10.2: upload sessions belong to the user).
// A device-wide owner map records which account each book was queued for or
// linked to, so an account switch never uploads one account's books to another.
//
// @coordinates-with: ShpindexBookUploader.swift

import CryptoKit
import Foundation
import OSLog

/// A server upload session that can be resumed: its id and the server's `chunk_size`.
struct ShpindexUploadSession: Codable, Equatable, Sendable {
    let id: String
    let chunkSize: Int
}

struct ShpindexUploadEntry: Codable, Equatable, Sendable {
    let fingerprintKey: String
    /// Server upload session id (`u-…`) once `POST /v1/uploads` started one.
    var uploadID: String?
    /// The `chunk_size` the server gave for `uploadID`; nil for sessions saved before it was kept.
    var chunkSize: Int?
    var attempts = 0
    /// Earliest time of the next attempt after a failure (backoff).
    var notBefore: Date?
    /// A permanent failure (e.g. `422 invalid_epub`): kept for the status count, never retried.
    var failed = false

    var session: ShpindexUploadSession? {
        get { uploadID.map { ShpindexUploadSession(id: $0, chunkSize: chunkSize ?? 0) } }
        set {
            uploadID = newValue?.id
            chunkSize = newValue?.chunkSize
        }
    }
}

struct ShpindexUploadQueueState: Codable, Equatable, Sendable {
    /// False until the account's one-time sweep of local books without a server id has run.
    var backfilled = false
    var entries: [ShpindexUploadEntry] = []

    /// Queues a book. One already queued stays as it is, except a refused one: importing the
    /// same book again clears the refusal so it gets a fresh attempt.
    mutating func enqueue(_ fingerprintKey: String) {
        if let index = entries.firstIndex(where: { $0.fingerprintKey == fingerprintKey }) {
            if entries[index].failed { entries[index] = .init(fingerprintKey: fingerprintKey) }
            return
        }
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
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexUpload")

    static func defaultDirectory() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "ShpindexUploads", directoryHint: .isDirectory)
    }

    func load(accountKey: String) throws -> ShpindexUploadQueueState {
        try read(ShpindexUploadQueueState.self, at: file(for: accountKey), resetIfCorrupt: true) ?? .init()
    }

    func save(_ state: ShpindexUploadQueueState, accountKey: String) throws {
        try write(state, to: file(for: accountKey))
    }

    /// Fingerprint key → hashed account key of the account the book belongs to.
    /// A file that no longer decodes throws instead of resetting: losing it would
    /// let the next account claim another account's books, so uploads stop instead.
    func loadOwners() throws -> [String: String] {
        try read([String: String].self, at: ownersFile, resetIfCorrupt: false) ?? [:]
    }

    func saveOwners(_ owners: [String: String]) throws {
        try write(owners, to: ownersFile)
    }

    static func ownerID(_ accountKey: String) -> String {
        SHA256.hash(data: Data(accountKey.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// With `resetIfCorrupt`, a file that no longer decodes is removed and treated
    /// as empty, so one bad write can never wedge a queue; read errors (e.g. file
    /// protection) always throw.
    private func read<Value: Decodable>(_ type: Value.Type, at url: URL, resetIfCorrupt: Bool) throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            guard resetIfCorrupt else {
                Self.logger.error("Upload owners file unreadable; uploads stay paused")
                throw error
            }
            Self.logger.error("Upload queue file unreadable; starting it over")
            try FileManager.default.removeItem(at: url)
            return nil
        }
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(
            to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private var ownersFile: URL { directory.appending(path: "owners.json") }

    private func file(for accountKey: String) -> URL {
        directory.appending(path: "\(Self.ownerID(accountKey)).json")
    }
}
