// Purpose: Task 0247 — a book opened from an Updates note is a visit. These pin the visit's
// bookkeeping (start, landing, turns that make it reading, Back to Updates, close), its telemetry,
// and that neither reader view model saves a visited place.
//
// @coordinates-with: ReaderVisit.swift, ReadiumEPUBReaderViewModel.swift, PDFReaderViewModel.swift

import Foundation
import ReadiumShared
import SwiftData
import Testing
@testable import Shpindle

@MainActor
@Suite("Updates note visits (task 0247)", .serialized)
struct ReaderVisitTests {
    private let fp = DocumentFingerprint(contentSHA256: String(repeating: "c", count: 64), fileByteCount: 10, format: .epub)
    private var key: String { fp.canonicalKey }

    private func place(_ href: String?, _ progression: Double? = nil, page: Int? = nil) -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fp, href: href, progression: progression, totalProgression: nil, cfi: nil, page: page,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    private func note(_ id: String = "n1", progression: Double? = 0.2) -> TeammateAnnotation {
        TeammateAnnotation(
            id: id, userId: "u-sara", kind: .note, quote: "a quote", note: "a thought", href: "OEBPS/ch2.xhtml",
            progression: progression, totalProgression: nil, page: nil, textBefore: nil, textAfter: nil)
    }

    /// A visit with its own link slot and notification bus, and the events it posted.
    @MainActor private final class Harness {
        let links = TeammateAnnotationLinkCenter()
        let bus = NotificationCenter()
        let visit: ReaderVisit
        var events: [ReaderVisit.Event] = []
        private var token: (any NSObjectProtocol)?
        init() {
            visit = ReaderVisit(links: links, notifications: bus)
            token = bus.addObserver(forName: .readerVisitDidChange, object: nil, queue: nil) { [weak self] note in
                guard let event = note.readerVisitEvent else { return }
                MainActor.assumeIsolated { self?.events.append(event) }
            }
        }
    }

    @Test("A link waiting for its reader already makes that book's reader a visitor; only that book's")
    func pendingLinkCounts() {
        let h = Harness()
        #expect(!h.visit.isVisiting(key))
        h.links.request(TeammateAnnotationLink(fingerprintKey: key, note: note()))
        #expect(h.visit.isVisiting(key))
        #expect(!h.visit.isVisiting("another-book"))
        #expect(!h.visit.isActive(key), "not started until the reader takes it")
        let link = h.links.take(forBook: key)!
        h.visit.start(link)
        #expect(h.visit.isActive(key) && h.visit.showsBackPill(key))
        #expect(h.events == [.start])
    }

    @Test("Turns count only after landing; the third turn away from the note makes the visit reading")
    func promotesAfterTurns() {
        let h = Harness()
        h.visit.start(TeammateAnnotationLink(fingerprintKey: key, note: note()))
        // Before landing: the saved place and the jump's reports are not turns.
        #expect(!h.visit.notePosition(place("OEBPS/ch9.xhtml", 0.5), forBook: key))
        #expect(h.visit.isActive(key))
        h.visit.landed(at: place("OEBPS/ch2.xhtml", 0.2), forBook: key)
        #expect(!h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.2), forBook: key), "a re-report of the same page")
        #expect(!h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.3), forBook: key))
        #expect(!h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.4), forBook: key))
        #expect(!h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.4), forBook: key), "still two turns")
        #expect(!h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.4), forBook: "another-book"))
        #expect(h.visit.isActive(key))
        #expect(h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.5), forBook: key))
        #expect(!h.visit.isActive(key) && !h.visit.showsBackPill(key))
        #expect(h.events == [.start, .promoted])
        #expect(ReaderVisit.promoteAfterTurns == 3)
    }

    @Test("Leaving the note's chapter makes the visit reading at once")
    func promotesOnChapterChange() {
        let h = Harness()
        h.visit.start(TeammateAnnotationLink(fingerprintKey: key, note: note()))
        h.visit.landed(at: place("OEBPS/ch2.xhtml", 0.2), forBook: key)
        #expect(h.visit.notePosition(place("/OEBPS/ch3.xhtml", 0.0), forBook: key))
        #expect(h.events == [.start, .promoted])
    }

    @Test("Back to Updates ends the visit as back and asks for the sheet at the row; a plain close does not")
    func backAndClose() {
        let h = Harness()
        let row = UUID()
        h.visit.start(TeammateAnnotationLink(fingerprintKey: key, note: note(), entryId: row))
        h.visit.backToUpdates(forBook: key)
        #expect(!h.visit.showsBackPill(key), "the pill goes as the book closes")
        #expect(h.visit.isVisiting(key), "still a visit until the reader is gone")
        h.visit.landed(at: place("OEBPS/ch2.xhtml", 0.2), forBook: key)
        #expect(!h.visit.notePosition(place("OEBPS/ch7.xhtml"), forBook: key), "nothing promotes a leaving visit")
        h.visit.readerClosed(forBook: key)
        #expect(!h.visit.isVisiting(key))
        #expect(h.events == [.start, .back])
        #expect(h.visit.takeReopenRequest() == .init(entryId: row))
        #expect(h.visit.takeReopenRequest() == nil, "taken once")

        h.visit.start(TeammateAnnotationLink(fingerprintKey: key, note: note(), entryId: row))
        h.visit.readerClosed(forBook: "another-book")
        #expect(h.visit.isActive(key), "another book's reader closing is not this visit's end")
        h.visit.readerClosed(forBook: key)
        #expect(h.events == [.start, .back, .start, .close])
        #expect(h.visit.takeReopenRequest() == nil)
    }

    @Test("A second note in the same book moves the visit to it; turns count again")
    func secondNoteRestarts() {
        let h = Harness()
        h.visit.start(TeammateAnnotationLink(fingerprintKey: key, note: note("n1")))
        h.visit.landed(at: place("OEBPS/ch2.xhtml", 0.2), forBook: key)
        h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.3), forBook: key)
        h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.4), forBook: key)
        h.visit.start(TeammateAnnotationLink(fingerprintKey: key, note: note("n2", progression: 0.6)))
        #expect(h.visit.active?.annotationId == "n2" && h.visit.active?.turns == 0)
        h.visit.landed(at: place("OEBPS/ch2.xhtml", 0.6), forBook: key)
        #expect(!h.visit.notePosition(place("OEBPS/ch2.xhtml", 0.7), forBook: key), "one turn, not three")
        #expect(h.events == [.start])
    }

    @Test("PR #256 review: a PDF visit promotes on its third page turn, not its first (pages are not chapters)")
    func pdfTurnThreshold() {
        let h = Harness()
        let link = TeammateAnnotationLink(fingerprintKey: key, note: TeammateAnnotation(
            id: "p1", userId: "u-sara", kind: .note, quote: "q", note: nil, href: nil,
            progression: nil, totalProgression: nil, page: 5, textBefore: nil, textAfter: nil))
        h.visit.start(link)
        h.visit.landed(at: place(nil, page: 5), forBook: key)
        #expect(!h.visit.notePosition(place(nil, page: 5), forBook: key), "the note's page again")
        #expect(!h.visit.notePosition(place(nil, page: 6), forBook: key), "one turn")
        #expect(!h.visit.notePosition(place(nil, page: 9), forBook: key), "a jump far away is a turn too")
        #expect(h.visit.isActive(key))
        #expect(h.visit.notePosition(place(nil, page: 10), forBook: key), "the third turn")
        #expect(h.events == [.start, .promoted])
        #expect(!ReaderVisit.leftChapter(place(nil, page: 1), place(nil, page: 5)))
        #expect(ReaderVisit.leftChapter(place("OEBPS/ch3.xhtml"), place("OEBPS/ch2.xhtml")))
    }

    @Test("PDF pages: a page change is a turn; any other page counts as leaving the chapter only by page")
    func pdfPages() {
        #expect(ReaderVisit.samePage(place(nil, page: 3), place(nil, page: 3)))
        #expect(!ReaderVisit.samePage(place(nil, page: 3), place(nil, page: 4)))
        #expect(ReaderVisit.sameChapter(place("OEBPS/ch2.xhtml#x"), place("ch2.xhtml")))
        #expect(!ReaderVisit.sameChapter(place("OEBPS/ch2.xhtml"), place("OEBPS/ch3.xhtml")))
    }

    @Test("Trace: visit-start on landing and visit-end with the place saved before; lines in a visit say so")
    func traceLines() {
        let h = Harness()
        var lines: [String] = []
        PositionTrace.sink = { lines.append($0) }
        defer { PositionTrace.sink = nil }
        h.links.request(TeammateAnnotationLink(fingerprintKey: key, note: note()))
        h.visit.noteSavedPlace(PositionTrace.Spot(href: "OEBPS/ch9.xhtml", progression: 0.5), forBook: key)
        h.visit.start(h.links.take(forBook: key)!)
        h.visit.noteSavedPlace(PositionTrace.Spot(href: "OEBPS/ch9.xhtml", progression: 0.5), forBook: key)
        h.visit.landed(at: place("OEBPS/ch2.xhtml", 0.2), forBook: key)
        h.visit.readerClosed(forBook: key)
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("snap ev=visit-start") == true)
        #expect(lines.first?.contains("href=OEBPS/ch9.xhtml prog=0.500000") == true, "the saved place, not the note")
        #expect(lines.first?.hasSuffix(" visit=1") == true)
        #expect(lines.last?.hasPrefix("snap ev=visit-end") == true)
        #expect(lines.last?.contains("href=OEBPS/ch9.xhtml") == true)
        #expect(lines.last?.hasSuffix(" end=close turns=0") == true)
        let turn = PositionTrace.turnLine(
            source: .tap(forward: true, x: 0.9, y: 0.5), book: key, from: nil, to: PositionTrace.Spot(), settled: true,
            app: "active", visit: true)
        #expect(turn.hasSuffix("app=active visit=1"))
        let plain = PositionTrace.turnLine(
            source: .tap(forward: true, x: 0.9, y: 0.5), book: key, from: nil, to: PositionTrace.Spot(), settled: true,
            app: "active", visit: false)
        #expect(plain.hasSuffix("app=active"))
    }
}

// MARK: - PDF jump history (PR #256 review)

@MainActor
@Suite("A PDF visit writes no jump history (task 0247)", .serialized)
struct ReaderVisitPDFHistoryTests {
    private func tempStore() -> ReaderJumpHistoryStore {
        ReaderJumpHistoryStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderVisitPDFHistory-\(UUID().uuidString)", isDirectory: true))
    }

    @Test("Paused: install, the note's jump, background and close leave the saved history; Forward survives")
    func pausedVisitKeepsHistory() async {
        let store = tempStore()
        let saved = ReaderJumpHistoryRecord(back: ["1"], forward: ["9"], last: "4")
        store.save(saved, key: "visit")
        let history = PDFJumpHistory()
        history.isPaused = true
        let session = history.beginSession(key: "visit", store: store) { PDFOpening(record: saved, position: .init(locator: nil)) }
        // An early jump (the note's) before install would be an early save: not while paused.
        history.recordJump(from: nil, to: 30, source: .annotation)
        #expect(history.flush() == nil)
        history.install(saved, key: "visit", openingAt: 4, openedFromSync: false, location: 30,
                        session: session, store: store)
        history.recordJump(from: 30, to: 40, source: .annotation)
        history.noteLocation(41)
        _ = history.flush()
        _ = history.endSession()
        await store.flushed()
        let record = await store.load(key: "visit")
        #expect(record?.back == ["1"])
        #expect(record?.forward == ["9"])
        #expect(record?.last == "4")
    }

    @Test("Promoted: unpausing writes the stacks and the page then")
    func promotedVisitWrites() async {
        let store = tempStore()
        let history = PDFJumpHistory()
        history.isPaused = true
        let session = history.beginSession(key: "promoted", store: store) { PDFOpening() }
        history.install(nil, key: "promoted", openingAt: 4, openedFromSync: false, location: 4,
                        session: session, store: store)
        history.recordJump(from: 4, to: 30, source: .annotation)
        history.noteLocation(33)
        await store.flushed()
        #expect(await store.load(key: "promoted") == nil)
        history.isPaused = false
        await store.flushed()
        let record = await store.load(key: "promoted")
        #expect(record?.back == ["4"])
        #expect(record?.last == "33")
    }
}

// MARK: - The readers don't save a visited place

@MainActor
@Suite("Visited places are not saved (task 0247)", .serialized)
struct ReaderVisitSaveTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(SchemaV18.models)
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private let fp = DocumentFingerprint(contentSHA256: String(repeating: "d", count: 64), fileByteCount: 99, format: .epub)

    private func readium(_ href: String, _ progression: Double) -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: RelativeURL(path: href)!, mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(progression: progression))
    }

    private func savedProgression(_ persistence: PersistenceActor) async throws -> Double? {
        try await persistence.loadShpindleLocator(bookFingerprintKey: fp.canonicalKey)?.legacyLocator?.progression
    }

    @Test("EPUB: a visit saves nothing on turns, background or close; a place from before it still flushes; reading saves")
    func epubVisit() async throws {
        let persistence = PersistenceActor(modelContainer: try makeContainer())
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fp.canonicalKey, title: "Visit", author: nil, coverImagePath: nil, fingerprint: fp,
            provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()))
        func reader() -> ReadiumEPUBReaderViewModel {
            ReadiumEPUBReaderViewModel(
                fileURL: URL(fileURLWithPath: "/dev/null/v.epub"), fingerprint: fp,
                persistence: persistence, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        }
        let first = reader()
        first.save(readiumLocator: readium("ch9.xhtml", 0.5))
        await first.closeAndFlush()
        #expect(try await savedProgression(persistence) == 0.5)

        // Opened for a note: the note's place and the turns after it are not saved.
        let visit = reader()
        visit.isVisiting = true
        #expect(await visit.restoredReadiumLocator() != nil)
        visit.save(readiumLocator: readium("ch2.xhtml", 0.2))
        visit.save(readiumLocator: readium("ch2.xhtml", 0.3))
        #expect(!visit.hasPendingPlace)
        await visit.onBackground()
        await visit.closeAndFlush()
        #expect(try await savedProgression(persistence) == 0.5, "the place saved before the visit")

        // A visit starting in an open book: the place the reader was on still flushes.
        let open = reader()
        _ = await open.restoredReadiumLocator()
        open.save(readiumLocator: readium("ch9.xhtml", 0.6))
        open.isVisiting = true
        open.save(readiumLocator: readium("ch2.xhtml", 0.2))
        await open.closeAndFlush()
        #expect(try await savedProgression(persistence) == 0.6)

        // The visit became reading: the place on screen saves.
        let promoted = reader()
        promoted.isVisiting = true
        _ = await promoted.restoredReadiumLocator()
        promoted.save(readiumLocator: readium("ch2.xhtml", 0.4))
        promoted.isVisiting = false
        promoted.save(readiumLocator: readium("ch2.xhtml", 0.4))
        await promoted.closeAndFlush()
        #expect(try await savedProgression(persistence) == 0.4)
    }

    private func pdfPlace(_ page: Int) -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: DocumentFingerprint(contentSHA256: String(repeating: "e", count: 64), fileByteCount: 5, format: .pdf),
            href: nil, progression: nil, totalProgression: nil, cfi: nil, page: page,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    private func pdfReader() -> (PDFReaderViewModel, MockPositionStore) {
        let store = MockPositionStore()
        let vm = PDFReaderViewModel(
            bookFingerprint: DocumentFingerprint(contentSHA256: String(repeating: "e", count: 64), fileByteCount: 5, format: .pdf),
            positionStore: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        vm.documentDidLoad(totalPages: 10)
        return (vm, store)
    }

    @Test("PDF: a visit saves no page on turns or close; a page from before it is what a close writes")
    func pdfVisit() async {
        let (cold, coldStore) = pdfReader()
        cold.isVisiting = true
        _ = cold.restorePosition(from: pdfPlace(2))
        cold.navigate(to: 7)
        cold.pageDidChange(to: 8)
        await cold.onBackground()
        await cold.close()
        #expect(await coldStore.saveCallCount == 0)

        let (open, openStore) = pdfReader()
        _ = open.restorePosition(from: pdfPlace(2))
        open.navigate(to: 4)
        open.isVisiting = true
        open.navigate(to: 7)
        await open.close()
        #expect(await openStore.position(forKey: open.bookFingerprintKey)?.page == 4)

        let (promoted, promotedStore) = pdfReader()
        promoted.isVisiting = true
        _ = promoted.restorePosition(from: pdfPlace(2))
        promoted.navigate(to: 7)
        promoted.visitBecameReading()
        #expect(!promoted.isVisiting)
        await promoted.close()
        #expect(await promotedStore.position(forKey: promoted.bookFingerprintKey)?.page == 7)
    }
}
