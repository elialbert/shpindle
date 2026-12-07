// Purpose: Task 0012 regression — a book whose only saved position was written
// by the removed WKWebView EPUB engine (a legacy `Locator`, no Readium
// envelope) must open in Readium at the saved chapter, the nearest chapter
// start, or the book start. Never a crash, never a jump to a missing resource.
//
// @coordinates-with ReadiumEPUBReaderViewModel+Navigation.swift,
//   ReadiumEPUBHost+Body.swift, PersistenceActor+ReadingPosition.swift

#if DEBUG && canImport(UIKit)

import Testing
import Foundation
import SwiftData
import ReadiumShared
@testable import vreader

@Suite("Readium opening a legacy-engine EPUB position (task 0012)")
@MainActor
struct ReadiumEPUBLegacyPositionTests {

    private let fp = DocumentFingerprint(
        contentSHA256: String(repeating: "c", count: 64),
        fileByteCount: 4096, format: .epub
    )

    private let spine = [
        "OEBPS/%E7%AC%AC%E4%B8%80%E7%AB%A0.xhtml",
        "OEBPS/chapter%202.xhtml",
        "OEBPS/chapter3.xhtml",
        "OEBPS/chapter4.xhtml",
    ]

    private func legacy(
        href: String?, progression: Double? = nil,
        totalProgression: Double? = nil, cfi: String? = nil
    ) -> vreader.Locator {
        vreader.Locator(
            bookFingerprint: fp, href: href, progression: progression,
            totalProgression: totalProgression, cfi: cfi, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
    }

    private func target(_ saved: vreader.Locator) -> ReadiumShared.Locator? {
        ReadiumEPUBReaderViewModel.legacyRestoreTarget(for: saved, spineHrefs: spine)
    }

    // MARK: - End to end: persisted row → real publication

    @Test func bookWithLegacyOnlyPosition_opensAndRestoresTheSavedChapter() async throws {
        let fixture = try #require(Bundle.main.url(
            forResource: "multi-chapter-epub", withExtension: "epub",
            subdirectory: RealDebugBridgeContext.fixtureBundleSubdirectory
        ))
        let fileURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("legacy-position-\(UUID().uuidString).epub")
        try FileManager.default.copyItem(at: fixture, to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let container = try ModelContainer(
            for: Schema(SchemaV11.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let persistence = PersistenceActor(modelContainer: container)
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fp.canonicalKey, title: "Legacy Position", author: nil,
            coverImagePath: nil, fingerprint: fp,
            provenance: PersistenceTestHelper.makeProvenance(),
            detectedEncoding: nil, addedAt: Date()))
        // What the removed engine wrote: OPF-relative href + CFI, no envelope.
        try await persistence.savePosition(
            bookFingerprintKey: fp.canonicalKey,
            locator: legacy(href: "chapter3.xhtml", progression: 0.5,
                            totalProgression: 0.625, cfi: "epubcfi(/6/8!/4/2/1:0)"),
            deviceId: "dev-1")

        let viewModel = ReadiumEPUBReaderViewModel(
            fileURL: fileURL, fingerprint: fp,
            persistence: persistence, deviceId: "dev-1")
        #expect(await viewModel.restoredReadiumLocator() == nil)
        await viewModel.open()
        guard case .ready(let publication) = viewModel.state else {
            Issue.record("publication did not open: \(viewModel.state)")
            return
        }

        let saved = try #require(
            try await persistence.loadPosition(bookFingerprintKey: fp.canonicalKey))
        let restore = try #require(ReadiumEPUBReaderViewModel.legacyRestoreTarget(
            for: saved, spineHrefs: publication.readingOrder.map(\.href)))
        #expect(restore.href.string == "OEBPS/chapter3.xhtml")
        #expect(restore.locations.progression == 0.5)
        await viewModel.closeAndFlush()
    }

    // MARK: - Href forms

    @Test func decodedLegacyHref_matchesPercentEncodedSpine() {
        #expect(target(legacy(href: "第一章.xhtml"))?.href.string == spine[0])
        #expect(target(legacy(href: "chapter 2.xhtml"))?.href.string == spine[1])
    }

    @Test func alreadyEncodedHref_isKeptAsIs() {
        #expect(target(legacy(href: spine[0]))?.href.string == spine[0])
    }

    // MARK: - Nearest equivalent

    @Test func unknownHref_fallsBackToChapterStartNearTotalProgression() {
        let restore = target(legacy(href: "gone.xhtml", progression: 0.4, totalProgression: 0.6))
        #expect(restore?.href.string == spine[2])
        #expect(restore?.locations.progression == nil)
    }

    @Test func cfiOnlyPosition_usesTotalProgression_elseBookStart() {
        let cfi = "epubcfi(/6/8!/4/2/1:0)"
        #expect(target(legacy(href: nil, totalProgression: 0.99, cfi: cfi))?.href.string == spine[3])
        #expect(target(legacy(href: nil, cfi: cfi)) == nil)
    }

    @Test func unknownHrefWithoutTotalProgression_opensAtBookStart() {
        #expect(target(legacy(href: "gone.xhtml", progression: 0.4)) == nil)
        #expect(target(legacy(href: "", progression: 0.4)) == nil)
    }

    // MARK: - Hostile numbers

    @Test func outOfRangeValues_areClamped() {
        #expect(target(legacy(href: "chapter3.xhtml", progression: 7))?.locations.progression == 1)
        #expect(target(legacy(href: "chapter3.xhtml", progression: -1))?.locations.progression == 0)
        #expect(target(legacy(href: "chapter3.xhtml", progression: .nan))?.locations.progression == nil)
        #expect(target(legacy(href: nil, totalProgression: 1e300))?.href.string == spine[3])
        #expect(target(legacy(href: nil, totalProgression: -5))?.href.string == spine[0])
        #expect(target(legacy(href: nil, totalProgression: .infinity)) == nil)
    }

    @Test func emptySpine_neverTraps() {
        #expect(ReadiumEPUBReaderViewModel.legacyRestoreTarget(
            for: legacy(href: nil, totalProgression: 0.5), spineHrefs: []) == nil)
    }
}

#endif
