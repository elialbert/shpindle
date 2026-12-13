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

    @Test("a book that survived its open is restored and keeps the flag")
    func match() {
        let (s, _) = makeStore()
        s.markOpening("epub:abc123:1024")
        s.markSurvived("epub:abc123:1024")
        #expect(s.restorableBook(in: [.stub()])?.fingerprintKey == "epub:abc123:1024")
        #expect(s.openBookKey != nil)
        #expect(s.isPending)
    }

    @Test("missing book falls back and clears the flag")
    func missing() {
        let (s, _) = makeStore()
        s.markOpening("gone")
        s.markSurvived("gone")
        #expect(s.restorableBook(in: [.stub()]) == nil)
        #expect(s.openBookKey == nil)
    }

    @Test("a book whose file is not on the device is not restored")
    func unreadable() {
        let (s, _) = makeStore()
        s.markOpening("epub:abc123:1024")
        s.markSurvived("epub:abc123:1024")
        #expect(s.restorableBook(in: [.stub(fileState: .remoteOnly)]) == nil)
        #expect(s.openBookKey == nil)
    }

    @Test("clear removes the flag")
    func clear() {
        let (s, _) = makeStore()
        s.markOpening("x")
        s.clear()
        #expect(s.openBookKey == nil)
        #expect(!s.isPending)
    }

    // MARK: - Task 0205: kill points

    @Test("killed while the book was still loading: the launch shows the library (crash-loop guard)")
    func killedWhileLoading() {
        let (s, d) = makeStore()
        s.markOpening("epub:abc123:1024")
        // Relaunch: a new store over the same defaults.
        let relaunched = OpenBookRestore(defaults: d)
        #expect(!relaunched.isPending)
        #expect(relaunched.restorableBook(in: [.stub()]) == nil)
        #expect(relaunched.openBookKey == nil)
    }

    @Test("sent to the background right after opening, then killed: the launch reopens it")
    func killedInBackgroundRightAfterOpening() {
        let (s, d) = makeStore()
        s.markOpening("epub:abc123:1024")
        // The app marks the open book survived when it leaves the screen.
        s.markOpenBookSurvived()
        let relaunched = OpenBookRestore(defaults: d)
        #expect(relaunched.restorableBook(in: [.stub()])?.fingerprintKey == "epub:abc123:1024")
    }

    @Test("a restore that is killed before the reader survives is not retried, one that survives is")
    func restoreThenKilled() {
        let (s, d) = makeStore()
        s.markOpening("epub:abc123:1024")
        s.markSurvived("epub:abc123:1024")
        // Launch 2 restores: the reader marks itself opening again.
        let second = OpenBookRestore(defaults: d)
        #expect(second.restorableBook(in: [.stub()]) != nil)
        second.markRestoring("epub:abc123:1024")
        // The restored reader appearing does not undo that.
        second.markOpening("epub:abc123:1024")
        // Launch 3, after a crash during that restore: library.
        #expect(OpenBookRestore(defaults: d).restorableBook(in: [.stub()]) == nil)

        // Same again, but the restored reader survives and goes to the background.
        s.markOpening("epub:abc123:1024")
        s.markSurvived("epub:abc123:1024")
        let fourth = OpenBookRestore(defaults: d)
        #expect(fourth.restorableBook(in: [.stub()]) != nil)
        fourth.markRestoring("epub:abc123:1024")
        fourth.markSurvived("epub:abc123:1024")
        #expect(OpenBookRestore(defaults: d).restorableBook(in: [.stub()]) != nil)
    }

    @Test("the reader appearing again for a book that survived keeps it restorable")
    func reappearKeepsSurvival() {
        let (s, _) = makeStore()
        s.markOpening("epub:abc123:1024")
        s.markSurvived("epub:abc123:1024")
        s.markOpening("epub:abc123:1024")
        #expect(s.isPending)
        s.markOpening("epub:other:1")
        #expect(!s.isPending)
    }

    @Test("leaving the screen with no book open changes nothing")
    func backgroundWithNothingOpen() {
        let (s, d) = makeStore()
        s.markOpenBookSurvived()
        #expect(d.object(forKey: OpenBookRestore.defaultsKey) == nil)
    }

    @Test("survival of a book that is no longer the open one changes nothing")
    func survivalOfAnotherBook() {
        let (s, _) = makeStore()
        s.markOpening("b")
        s.markSurvived("a")
        #expect(!s.isPending)
    }

    @Test("an older plain-string flag (before 0205) is read as a survived open")
    func legacyValue() {
        let (s, d) = makeStore()
        d.set("epub:abc123:1024", forKey: OpenBookRestore.defaultsKey)
        #expect(s.restorableBook(in: [.stub()])?.fingerprintKey == "epub:abc123:1024")
    }

    @Test("a damaged flag is cleared and the library shows")
    func damagedValue() {
        let (s, d) = makeStore()
        d.set(["key": 42, "loading": "yes"], forKey: OpenBookRestore.defaultsKey)
        #expect(!s.isPending)
        #expect(s.restorableBook(in: [.stub()]) == nil)
        #expect(d.object(forKey: OpenBookRestore.defaultsKey) == nil)
        d.set(Data([1, 2, 3]), forKey: OpenBookRestore.defaultsKey)
        #expect(s.restorableBook(in: [.stub()]) == nil)
        #expect(d.object(forKey: OpenBookRestore.defaultsKey) == nil)
    }

    @Test("launch argument gating")
    func gating() {
        #expect(OpenBookRestore.isEnabled(arguments: []))
        #expect(!OpenBookRestore.isEnabled(arguments: ["--uitesting"]))
        #expect(OpenBookRestore.isEnabled(arguments: ["--uitesting", "--restore-open-book"]))
        #expect(!OpenBookRestore.isEnabled(arguments: ["--no-restore-open-book"]))
    }
}
