// Purpose: Shpindle's own EPUB parser alongside the Readium open. Readium does
// not expose the OPF spine hrefs to app code, so TTS follow (offset→href map)
// and the position broadcast (TOC current-chapter highlight) key off the
// parser's OPF-relative spine hrefs.
//
// @coordinates-with: ReadiumEPUBHost.swift (state), ReadiumEPUBHost+Body.swift,
//   ReadiumEPUBHost+TTSFollow.swift, ReadiumPositionBroadcast.swift

#if canImport(UIKit)
import SwiftUI
import ReadiumShared

extension ReadiumEPUBHost {

    /// Opens Shpindle's EPUB parser and captures the OPF-relative spine hrefs.
    /// Non-fatal on failure — TTS follow and the TOC highlight stay unavailable.
    func openParser() async {
        guard epubParser == nil else { return }
        let parser = EPUBParser()
        do {
            let metadata = try await parser.open(url: fileURL)
            epubParser = parser
            epubSpineHrefs = metadata.spineItems.map(\.href)
        } catch {
            // Logged by the parser.
        }
    }

    /// Builds the Shpindle `Locator` for a Readium relocate, with its href
    /// normalized to the OPF-relative spine form.
    func currentShpindleLocator(from readiumLocator: ReadiumShared.Locator?) -> Locator? {
        Self.shpindleLocator(
            from: readiumLocator, lastKnown: lastKnownReadiumLocator,
            fingerprint: fingerprint, spineHrefs: epubSpineHrefs
        )
    }

    /// `currentShpindleLocator(from:)` without the view state, for tests.
    static func shpindleLocator(
        from readiumLocator: ReadiumShared.Locator?,
        lastKnown: ReadiumShared.Locator?,
        fingerprint: DocumentFingerprint,
        spineHrefs: [String]
    ) -> Locator? {
        guard let href = readiumLocator?.href.string ?? lastKnown?.href.string
        else { return nil }
        let progression = readiumLocator?.locations.progression
            ?? lastKnown?.locations.progression
        // Task 0180: the reading-session recorder and "Mark as finished?" read
        // the book-wide progression off `.readerPositionDidChange`.
        let totalProgression = readiumLocator?.locations.totalProgression
            ?? lastKnown?.locations.totalProgression
        let raw = Locator(
            bookFingerprint: fingerprint,
            href: href,
            progression: progression,
            totalProgression: totalProgression, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        return ReadiumPositionBroadcast.normalized(raw, toSpineHrefs: spineHrefs)
    }
}
#endif
