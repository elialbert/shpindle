// Purpose: Loads the whole-book plain text that read-aloud (TTS) speaks from.
// Formerly part of the removed AI coordinator; kept because TTS needs it.
//
// Key decisions:
// - TXT/MD read as UTF-8, PDF via PDFKit page strings, EPUB via spine items + HTML strip.
// - AZW3/MOBI is not handled here; the Foliate WebView extracts its own text.
//
// @coordinates-with: TTSTextSource.swift, ReaderContainerView+Sheets.swift

import Foundation
import PDFKit

enum ReaderTTSTextLoader {

    /// Returns the plain text of the book at `fileURL`, or nil when the format is
    /// unsupported or the file has no extractable text.
    static func loadText(fileURL: URL, format: String) async -> String? {
        let text: String? = await Task.detached {
            switch format {
            case "txt", "md":
                return try? String(contentsOf: fileURL, encoding: .utf8)
            case "pdf":
                guard let doc = PDFKit.PDFDocument(url: fileURL) else { return nil }
                var pages: [String] = []
                for i in 0..<doc.pageCount {
                    if let page = doc.page(at: i), let text = page.string {
                        pages.append(text)
                    }
                }
                return pages.joined(separator: "\n\n")
            case "epub":
                return await epubText(fileURL: fileURL)
            default:
                return nil
            }
        }.value
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private static func epubText(fileURL: URL) async -> String? {
        let parser = EPUBParser()
        do {
            let metadata = try await parser.open(url: fileURL)
            var parts: [String] = []
            for item in metadata.spineItems {
                guard let xhtml = try? await parser.contentForSpineItem(href: item.href) else { continue }
                let plain = EPUBTextExtractor.stripHTML(xhtml)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty { parts.append(plain) }
            }
            await parser.close()
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        } catch {
            await parser.close()
            return nil
        }
    }
}
