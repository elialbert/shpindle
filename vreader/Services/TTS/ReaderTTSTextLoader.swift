// Purpose: Loads the whole-book plain text that read-aloud (TTS) speaks from.
// Formerly part of the removed AI coordinator; kept because TTS needs it.
//
// Key decisions:
// - PDF via PDFKit page strings, EPUB via spine items + HTML strip.
// - AZW3/MOBI has no reader (task 0033), so no text is loaded for it.
// - Task 0126: EPUB also returns each spine's span in the text, so read-aloud can
//   start at the page on screen instead of offset 0. Spans come from
//   `ReadiumTTSFollowMapper.buildEntries`, the same table the follow-along uses.
//
// @coordinates-with: ReaderContainerView+Sheets.swift

import Foundation
import PDFKit

enum ReaderTTSTextLoader {

    /// The text read aloud for the book at `fileURL` plus, for EPUB, each spine
    /// document's span in it. Nil when the format is unsupported or the file has
    /// no extractable text.
    static func loadBookText(fileURL: URL, format: String) async -> TTSBookText? {
        let book: TTSBookText? = await Task.detached {
            switch format {
            case "pdf":
                guard let doc = PDFKit.PDFDocument(url: fileURL) else { return nil }
                var pages: [String] = []
                for i in 0..<doc.pageCount {
                    if let page = doc.page(at: i), let text = page.string {
                        pages.append(text)
                    }
                }
                return TTSBookText(text: pages.joined(separator: "\n\n"), sections: [])
            case "epub":
                return await epubText(fileURL: fileURL)
            default:
                return nil
            }
        }.value
        guard let book, !book.text.isEmpty else { return nil }
        return book
    }

    private static func epubText(fileURL: URL) async -> TTSBookText? {
        let parser = EPUBParser()
        do {
            let metadata = try await parser.open(url: fileURL)
            var spineTexts: [(href: String, text: String)] = []
            for item in metadata.spineItems {
                guard let xhtml = try? await parser.contentForSpineItem(href: item.href) else { continue }
                spineTexts.append((href: item.href, text: EPUBTextExtractor.stripHTML(xhtml)))
            }
            await parser.close()
            return book(fromSpineTexts: spineTexts)
        } catch {
            await parser.close()
            return nil
        }
    }

    /// Joins per-spine stripped text the way read-aloud speaks it (trim, skip
    /// empties, "\n\n" between) and records where each spine lands.
    static func book(fromSpineTexts spineTexts: [(href: String, text: String)]) -> TTSBookText? {
        let parts = spineTexts
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return TTSBookText(
            text: parts.joined(separator: "\n\n"),
            sections: ReadiumTTSFollowMapper.buildEntries(spineTexts: spineTexts))
    }
}
