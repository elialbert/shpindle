// Purpose: The position-offer prompt text and chapter lookup (task 0101, §16.6).

import Foundation
import Testing
@testable import Shpindle

@Suite("Position offer prompt (task 0101)")
struct ShpindexPositionOfferPromptTests {
    private let epub = DocumentFingerprint(contentSHA256: String(repeating: "e", count: 64), fileByteCount: 10, format: .epub)
    private let pdf = DocumentFingerprint(contentSHA256: String(repeating: "f", count: 64), fileByteCount: 10, format: .pdf)

    private func locator(_ fingerprint: DocumentFingerprint, href: String? = nil, page: Int? = nil) -> Locator {
        Locator(
            bookFingerprint: fingerprint, href: href, progression: nil, totalProgression: nil, cfi: nil,
            page: page, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
    }

    @Test func messageReadsLikeTheSpec() {
        #expect(ShpindexPositionOfferPrompt.message(deviceName: "iPad", chapter: "Chapter 9", totalProgression: 0.513)
            == "Your iPad is at Chapter 9 (51%). Go there?")
        #expect(ShpindexPositionOfferPrompt.message(deviceName: nil, chapter: nil, totalProgression: 0.5)
            == "Your other device is at 50%. Go there?")
        #expect(ShpindexPositionOfferPrompt.message(deviceName: " ", chapter: "Two", totalProgression: .nan)
            == "Your other device is at Two. Go there?")
        #expect(ShpindexPositionOfferPrompt.message(deviceName: "Mac", chapter: nil, totalProgression: nil)
            == "Your Mac is at another place in this book. Go there?")
        let long = String(repeating: "x", count: 200)
        let message = ShpindexPositionOfferPrompt.message(deviceName: "iPad", chapter: long, totalProgression: nil)
        #expect(message.count < 120)
    }

    @Test func epubChapterMatchesContainerRelativeHref() {
        let entries = [
            TOCEntry(title: "One", level: 0, locator: locator(epub, href: "chapter1.xhtml")),
            TOCEntry(title: "Three", level: 0, locator: locator(epub, href: "chapter3.xhtml"), sequenceIndex: 2),
        ]
        let title = ShpindexPositionOfferPrompt.chapterTitle(
            for: locator(epub, href: "OEBPS/chapter3.xhtml"), entries: entries, spineHrefs: []
        )
        #expect(title == "Three")
        #expect(ShpindexPositionOfferPrompt.chapterTitle(
            for: locator(epub, href: "OEBPS/missing.xhtml"), entries: entries, spineHrefs: []
        ) == nil)
    }

    @Test func pdfChapterByPageOrPageNumber() {
        let entries = [
            TOCEntry(title: "Intro", level: 0, locator: locator(pdf, page: 0)),
            TOCEntry(title: "Methods", level: 0, locator: locator(pdf, page: 10), sequenceIndex: 1),
        ]
        #expect(ShpindexPositionOfferPrompt.chapterTitle(for: locator(pdf, page: 11), entries: entries, spineHrefs: []) == "Methods")
        #expect(ShpindexPositionOfferPrompt.chapterTitle(for: locator(pdf, page: 4), entries: [], spineHrefs: []) == "page 5")
    }

    // MARK: - Task 0105: answering vs. sync refresh

    @Test func refreshStartedBeforeAnAnswerIsDiscarded() {
        var gate = ShpindexPositionOfferGate()
        let ticket = try! #require(gate.beginRefresh())
        do { let began = gate.beginAnswer(); #expect(began) }
        // The sync's read finishes while the answer is stored: it must not re-show the offer.
        #expect(!gate.accepts(ticket))
        gate.endAnswer()
        // Nor after the answer is stored: the read predates it.
        #expect(!gate.accepts(ticket))
    }

    @Test func noRefreshWhileAnsweringAndAFreshOneAfter() {
        var gate = ShpindexPositionOfferGate()
        do { let began = gate.beginAnswer(); #expect(began) }
        #expect(gate.beginRefresh() == nil)
        gate.endAnswer()
        let ticket = try! #require(gate.beginRefresh())
        #expect(gate.accepts(ticket))
    }

    @Test func secondAnswerWhileOneIsStoredIsIgnored() {
        var gate = ShpindexPositionOfferGate()
        do { let began = gate.beginAnswer(); #expect(began) }
        do { let began = gate.beginAnswer(); #expect(!began) }
        gate.endAnswer()
        do { let began = gate.beginAnswer(); #expect(began) }
    }

    @Test func goAlwaysNavigatesStayNever() {
        #expect(ShpindexPositionOfferGate.navigates(after: .go))
        #expect(!ShpindexPositionOfferGate.navigates(after: .stay))
    }

    // MARK: - Task 0123: an offer for the place the user just went to

    @Test func offerForThePlaceJustGoneToIsSuppressed() {
        func data(_ href: String, _ progression: Double) -> Data {
            Data(#"{"href":"\#(href)","type":"application/xhtml+xml","locations":{"progression":\#(progression),"totalProgression":0.5}}"#.utf8)
        }
        var gate = ShpindexPositionOfferGate()
        #expect(!gate.suppresses(data("ch9.xhtml", 0.2)))
        gate.noteNavigated(to: data("ch9.xhtml", 0.2))
        // The same offer again (failed store), or a replacement at the same place.
        #expect(gate.suppresses(data("ch9.xhtml", 0.2)))
        // A different place is still offered.
        #expect(!gate.suppresses(data("ch11.xhtml", 0.2)))
    }
}
