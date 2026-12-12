// Purpose: Crash-durable copy of the prefs sync state (task 0137, review round 1).
// UserDefaults flushes to disk some time after `set`, while the feed cursor lives in
// SwiftData and commits at once. Before the cursor commits, the state is also written
// here and synced to stable storage, so a crash cannot leave a committed cursor over
// lost pref rows.
//
// Key decisions:
// - Write to a temp file, F_FULLFSYNC it, rename over the target, then sync the directory.
// - The state carries a save generation; on load the higher of this file and UserDefaults wins.
// - Optional: with no directory the engine falls back to `UserDefaults.synchronize()`.

import CryptoKit
import Foundation

struct ShpindexPrefsDurableFile: Sendable {
    let directory: URL

    static func appSupport() -> ShpindexPrefsDurableFile? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return ShpindexPrefsDurableFile(directory: base.appendingPathComponent("ShpindexPrefs", isDirectory: true))
    }

    private func url(for account: String) -> URL {
        // A fixed-length digest: any account key fits the filename limit.
        let name = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("prefs-state-\(name).json")
    }

    func read(account: String) -> Data? {
        guard let data = try? Data(contentsOf: url(for: account)), data.count < 1_000_000 else { return nil }
        return data
    }

    /// True once the bytes are on stable storage.
    func write(_ data: Data, account: String) -> Bool {
        let target = url(for: account)
        let temp = target.appendingPathExtension("tmp")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: temp)
        } catch { return false }
        guard Self.flush(path: temp.path) else { return false }
        guard rename(temp.path, target.path) == 0 else { return false }
        return Self.flush(path: directory.path)
    }

    private static func flush(path: String) -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) == 0 { return true }
        return fsync(fd) == 0
    }
}
