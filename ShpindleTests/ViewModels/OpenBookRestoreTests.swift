import Testing
import Foundation
@testable import Shpindle

@Suite("OpenBookRestore")
struct OpenBookRestoreTests {
    private func makeStore() -> (OpenBookRestore, UserDefaults) {
        let d = UserDefaults(suiteName: "OpenBookRestoreTests-\(UUID().uuidString)")!
        return (OpenBookRestore(defaults: d), d)
    }

    @Test("nothing stored returns nil")
    func none() {
        let (s, _) = makeStore()
        #expect(s.restorableBook(in: [.stub()]) == nil)
    }

    @Test("stored key matching a book returns it and keeps the flag")
    func match() {
        let (s, _) = makeStore()
        s.markOpen("epub:abc123:1024")
        #expect(s.restorableBook(in: [.stub()])?.fingerprintKey == "epub:abc123:1024")
        #expect(s.openBookKey != nil)
    }

    @Test("missing book falls back and clears the flag")
    func missing() {
        let (s, _) = makeStore()
        s.markOpen("gone")
        #expect(s.restorableBook(in: [.stub()]) == nil)
        #expect(s.openBookKey == nil)
    }

    @Test("clear removes the flag")
    func clear() {
        let (s, _) = makeStore()
        s.markOpen("x")
        s.clear()
        #expect(s.openBookKey == nil)
    }

    @Test("launch argument gating")
    func gating() {
        #expect(OpenBookRestore.isEnabled(arguments: []))
        #expect(!OpenBookRestore.isEnabled(arguments: ["--uitesting"]))
        #expect(OpenBookRestore.isEnabled(arguments: ["--uitesting", "--restore-open-book"]))
        #expect(!OpenBookRestore.isEnabled(arguments: ["--no-restore-open-book"]))
    }
}
