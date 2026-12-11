// Purpose: Task 0127 — the reading place is kept by its text. A saved chapter
// progression alone lands one page off once the chapter paginates differently
// (a new build, a settings change, another device), so the text at the top of
// the page travels with the position and the reopen checks it. These pin the
// pieces that do not need a render; ReaderRenderReopenTests covers the reopen.
//
// @coordinates-with: vreader/Views/Reader/ReadiumTextAnchor.swift,
//   vreader/ViewModels/ReadiumEPUBReaderViewModel+Mapping.swift,
//   vreader/Services/Ink/Sync/ShpindexPositionSync.swift

import Foundation
import ReadiumShared
import Testing
@testable import vreader

@Suite("Reading place kept by text (task 0127)")
struct ReadiumTextAnchorTests {

    private func locator(
        progression: Double = 0.25, text: ReadiumShared.Locator.Text = .init()
    ) throws -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: try #require(AnyURL(string: "OEBPS/chapter1.xhtml")),
            mediaType: .xhtml,
            locations: .init(progression: progression, totalProgression: 0.4, position: 12),
            text: text)
    }

    private let quote = ReadiumShared.Locator.Text(
        after: " and writes it down.", before: "Para 067. ", highlight: "The keeper counts tide 067")

    // MARK: - The cause

    /// A saved progression is a page start in the layout it was saved under
    /// (page 10 of 40 starts at 0.25). Under another page count the restore
    /// snaps to whichever page holds 0.25, and that page starts elsewhere:
    /// earlier text with 43 pages, page 9 with 37. Which text it starts with
    /// depends on where the layout put it, so the progression cannot say.
    @Test func aSavedProgressionNamesAnotherPageOnceThePageCountChanges() {
        let saved = 10.0 / 40.0
        let wanted = { (pages: Int) in Int((saved * Double(pages) + 0.002).rounded(.down)) }
        #expect(wanted(40) == 10)
        // Same index, but it now starts 10/43 of the way in, before the saved text.
        #expect(wanted(43) == 10)
        #expect(Double(wanted(43)) / 43 < saved)
        #expect(wanted(37) == 9)
    }

    // MARK: - Restore target

    @Test func restoreRunsOnTheProgressionWithTheTextSetAside() throws {
        let split = ReadiumTextAnchor.splitForRestore(try locator(text: quote))
        let target = try #require(split.target)
        #expect(target.text.highlight == nil)
        #expect(target.text.before == nil)
        #expect(target.locations.progression == 0.25)
        #expect(target.href.string == "OEBPS/chapter1.xhtml")
        #expect(split.anchor == quote)
    }

    @Test func aPositionWithoutTextRestoresAsBefore() throws {
        let plain = try locator()
        let split = ReadiumTextAnchor.splitForRestore(plain)
        #expect(split.target == plain)
        #expect(split.anchor == nil)
        #expect(ReadiumTextAnchor.splitForRestore(nil).target == nil)
    }

    @Test func blankTextIsNoAnchor() throws {
        let blank = try locator(text: .init(after: "x", before: "y", highlight: " \n\t "))
        #expect(ReadiumTextAnchor.splitForRestore(blank).anchor == nil)
    }

    @Test func savedTextIsBoundedKeepingWhatIsNextToTheQuote() {
        let long = String(repeating: "a", count: 1000) + "END"
        let start = "START" + String(repeating: "b", count: 1000)
        let text = ReadiumTextAnchor.usable(.init(after: start, before: long, highlight: start))
        #expect(text?.before?.count == ReadiumTextAnchor.maxFieldLength)
        #expect(text?.before?.hasSuffix("END") == true)
        #expect(text?.highlight?.hasPrefix("START") == true)
        #expect(text?.after?.count == ReadiumTextAnchor.maxFieldLength)
    }

    @Test func aPageFoundByTextIsPassedOnAsThatPagesStart() throws {
        let moved = ReadiumTextAnchor.locator(
            try locator(text: quote), at: .init(index: 9, count: 37))
        #expect(moved.locations.progression == 9.0 / 37.0)
        #expect(moved.text.highlight == nil)
        #expect(moved.href.string == "OEBPS/chapter1.xhtml")
    }

    // MARK: - Script results (untrusted)

    @Test func pageResultsOutsideTheChapterAreRejected() {
        #expect(ReadiumTextAnchor.decodePage([9, 37]) == .init(index: 9, count: 37))
        #expect(ReadiumTextAnchor.decodePage([37, 37]) == nil)
        #expect(ReadiumTextAnchor.decodePage([-1, 37]) == nil)
        #expect(ReadiumTextAnchor.decodePage([0, 0]) == nil)
        #expect(ReadiumTextAnchor.decodePage(nil) == nil)
        #expect(ReadiumTextAnchor.decodePage(["9", 37]) == nil)
    }

    @Test func captureResultsBecomeLocatorText() {
        let text = ReadiumTextAnchor.decodeCapture(["Para 067. ", "The keeper", " counts"])
        #expect(text == .init(after: " counts", before: "Para 067. ", highlight: "The keeper"))
        #expect(ReadiumTextAnchor.decodeCapture(["", "   ", ""]) == nil)
        #expect(ReadiumTextAnchor.decodeCapture(["a", "b"]) == nil)
        #expect(ReadiumTextAnchor.decodeCapture(nil) == nil)
    }

    @Test func theLocateScriptCarriesTheQuoteAsJSON() throws {
        let hostile = ReadiumShared.Locator.Text(highlight: "\"); alert(1); (\"")
        let script = try #require(ReadiumTextAnchor.locateScript(hostile))
        // The quote's own quotation marks arrive escaped, inside a JSON string.
        #expect(script.contains(#"["","\"); alert(1); (\"",""]"#))
        #expect(ReadiumTextAnchor.locateScript(.init(highlight: "  ")) == nil)
    }

    // MARK: - The anchor travels with the position

    @Test func theStoredPositionKeepsItsText() throws {
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "e", count: 64), fileByteCount: 1, format: .epub)
        let envelope = try #require(ReadiumEPUBReaderViewModel.makeVReaderLocator(
            from: try locator(text: quote), fingerprintKey: fingerprint.canonicalKey,
            fingerprint: fingerprint, originalFormat: .epub))
        let restored = try #require(ReadiumEPUBReaderViewModel.readiumLocator(from: envelope))
        #expect(restored.text == quote)
        #expect(restored.locations.progression == 0.25)
    }

    @Test func aSyncedPositionKeepsItsText() throws {
        let json = try locator(text: quote).jsonString()
        let normalized = try #require(ShpindexPositionLocator.normalize(Data(json.utf8)))
        let synced = try ReadiumShared.Locator(jsonString: String(decoding: normalized, as: UTF8.self))
        #expect(synced?.text == quote)
    }
}
