// Purpose: Tests for ReaderSearchCoordinator's Bug #264 fix —
// `wipeSearchIndex(at:)` gives the DEBUG reset a clean persistent FTS store.
//
// @coordinates-with: ReaderSearchCoordinator.swift,
//   RealDebugBridgeContext.swift (reset wipe), GH #1141 (Bug #264)

import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderSearchCoordinator — Bug #264 stale-FTS-row handling")
struct ReaderSearchCoordinatorBug264Tests {

    // MARK: - wipeSearchIndex(at:)

    @Test("wipeSearchIndex removes the directory and is idempotent")
    func wipeRemovesDirectoryIdempotently() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shpindle-bug264-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbFile = dir.appendingPathComponent("search.sqlite3")
        try Data("stale".utf8).write(to: dbFile)
        #expect(FileManager.default.fileExists(atPath: dbFile.path))

        ReaderSearchCoordinator.wipeSearchIndex(at: dir)
        #expect(FileManager.default.fileExists(atPath: dir.path) == false)

        // Idempotent — a second wipe on the absent directory does not throw.
        ReaderSearchCoordinator.wipeSearchIndex(at: dir)
        #expect(FileManager.default.fileExists(atPath: dir.path) == false)
    }
}
