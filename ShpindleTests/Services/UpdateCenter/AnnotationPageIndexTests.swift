// Task 0248: the page label an Updates conversation shows for a note is the label the reader
// shows there. EPUB fixtures with and without a print page-list are opened the reader's way
// (`ReadiumEPUBReaderViewModel` + `ReaderPageMapBuilder`) and compared with the conversation's
// index; PDF is compared with the bottom bar's label.

import CryptoKit
import Foundation
import Testing
@testable import Shpindle

@MainActor
@Suite("AnnotationPageIndex")
struct AnnotationPageIndexTests {

    private static let hrefs = ["text/one.xhtml", "text/two.xhtml", "text/three.xhtml"]

    /// Three ~3 KB chapters (a few Readium positions each); `pageList` adds an EPUB 3 page-list.
    private func makeEPUB(pageList: Bool) throws -> (url: URL, key: String) {
        let paragraph = "<p>" + String(repeating: "Lorem ipsum dolor sit amet. ", count: 20) + "</p>"
        func chapter(_ title: String, anchors: [String]) -> Data {
            let marks = anchors.map { "<span id=\"\($0)\"/>" + paragraph + paragraph }.joined()
            return Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>\(title)</title></head>
            <body><h1>\(title)</h1>\(marks)\(paragraph)\(paragraph)</body></html>
            """.utf8)
        }
        var manifest = ""
        var spine = ""
        for (index, href) in Self.hrefs.enumerated() {
            manifest += "<item id=\"c\(index)\" href=\"\(href)\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"c\(index)\"/>"
        }
        let pages = pageList ? """
            <nav epub:type="page-list"><ol>
            <li><a href="text/one.xhtml#pi">i</a></li><li><a href="text/one.xhtml#pii">ii</a></li>
            <li><a href="text/two.xhtml#p1">1</a></li><li><a href="text/two.xhtml#p2">2</a></li>
            <li><a href="text/three.xhtml#p3">3</a></li>
            </ol></nav>
            """ : ""
        let nav = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><title>Nav</title></head><body>
            <nav epub:type="toc"><ol><li><a href="text/one.xhtml">One</a></li>
            <li><a href="text/two.xhtml">Two</a></li><li><a href="text/three.xhtml">Three</a></li></ol></nav>
            \(pages)</body></html>
            """.utf8)
        let opf = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">t0248</dc:identifier>
            <dc:title>Pages</dc:title><dc:language>en</dc:language></metadata>
            <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\(manifest)</manifest>
            <spine>\(spine)</spine></package>
            """.utf8)
        let container = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8)
        let archive = try ZIPWriter.createArchive(entries: [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: container),
            .init(name: "OPS/book.opf", data: opf),
            .init(name: "OPS/nav.xhtml", data: nav),
            .init(name: "OPS/text/one.xhtml", data: chapter("One", anchors: ["pi", "pii"])),
            .init(name: "OPS/text/two.xhtml", data: chapter("Two", anchors: ["p1", "p2"])),
            .init(name: "OPS/text/three.xhtml", data: chapter("Three", anchors: ["p3"])),
        ])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pages-\(UUID()).epub")
        try archive.write(to: url)
        let fingerprint = DocumentFingerprint(
            contentSHA256: SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined(),
            fileByteCount: Int64(archive.count), format: .epub)
        return (url, fingerprint.canonicalKey)
    }

    /// The map the reader builds for this file, the way `ReadiumEPUBHost.loadPageMap` does.
    private func readerMap(_ url: URL) async throws -> ReaderPageMap {
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case .ready(let publication) = viewModel.state else {
            Issue.record("the reader could not open the fixture"); throw CancellationError()
        }
        defer { viewModel.close() }
        return try #require(await ReaderPageMapBuilder.build(from: publication))
    }

    @Test func epubWithAPrintPageListLabelsANoteAsTheReaderDoes() async throws {
        let book = try makeEPUB(pageList: true)
        defer { try? FileManager.default.removeItem(at: book.url) }
        let reader = try await readerMap(book.url)
        let index = try #require(await AnnotationPageIndex.buildEPUB(fileURL: book.url, key: book.key))
        #expect(index.map == reader)
        #expect(reader.usesPrintLabels)
        let spans = try #require(index.spans)
        let two = try #require(spans.spans.first { $0.href.hasSuffix("text/two.xhtml") })

        // A note at the start of chapter two, and one three quarters in.
        let start = AnnotationPageLabel.epub(map: index.map, totalProgression: two.start, href: nil, progression: nil)
        #expect(start == reader.title(forFraction: two.start))
        #expect(start == "Page 1 of 3")
        let late = two.start + (two.end - two.start) * 0.75
        #expect(AnnotationPageLabel.epub(map: index.map, totalProgression: late, href: nil, progression: nil)
                == "Page 2 of 3")
        // Same spot with only href + progression (as stored, OPF-relative).
        #expect(AnnotationPageLabel.epub(
            map: index.map, totalProgression: nil, href: "text/two.xhtml", progression: 0.75, spans: spans)
                == "Page 2 of 3")
        #expect(AnnotationPageLabel.epub(map: index.map, totalProgression: 0, href: nil, progression: nil)
                == "Page i of 3")

        // Stored where the reader reads its map from, so the next ask (and the reader) is free.
        #expect(ReaderPageMapCache.load(key: book.key) == reader)
        let cached = await AnnotationPageIndex.cachedEPUB(key: book.key)
        #expect(cached?.map == reader)
        #expect(cached?.spans == spans)
        ResourceSpansCache.remove(key: book.key)
    }

    @Test func epubWithoutAPageListUsesReadiumPositionsAsTheReaderDoes() async throws {
        let book = try makeEPUB(pageList: false)
        defer { try? FileManager.default.removeItem(at: book.url) }
        let reader = try await readerMap(book.url)
        let index = try #require(await AnnotationPageIndex.buildEPUB(fileURL: book.url, key: book.key))
        #expect(index.map == reader)
        #expect(!reader.usesPrintLabels)
        #expect(reader.count >= 6, "several positions per chapter")
        for fraction in [0, 0.18, 0.5, 0.73, 0.99] {
            let label = AnnotationPageLabel.epub(map: index.map, totalProgression: fraction, href: nil, progression: nil)
            #expect(label == reader.title(forFraction: fraction))
        }
        #expect(AnnotationPageLabel.epub(map: index.map, totalProgression: 0, href: nil, progression: nil)
                == "Page 1 of \(reader.count)")
        ResourceSpansCache.remove(key: book.key)
    }

    @Test func unreadableEPUBGivesNoIndex() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("broken-\(UUID()).epub")
        try Data("not a zip".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await AnnotationPageIndex.buildEPUB(fileURL: url, key: "broken-\(UUID())") == nil)
    }

    @Test func pdfLabelIsTheBottomBarsLabel() async throws {
        let url = try #require(Bundle.main.url(
            forResource: "multi-page-pdf", withExtension: "pdf", subdirectory: "DebugFixtures"))
        let total = await AnnotationPageIndex.pdfPageCount(fileURL: url)
        #expect(total == 6)
        #expect(AnnotationPageLabel.pdf(page: 2, totalPages: total) == "Page 3 of 6")
        #expect(AnnotationPageLabel.pdf(page: 2, totalPages: total)
                == PDFProgressHelper.pageLabel(currentPageIndex: 2, totalPages: total))
        // The same label the PDF page map gives at that page's fraction.
        let fraction = PDFProgressHelper.progressForPage(currentPageIndex: 2, totalPages: total)
        #expect(AnnotationPageLabel.pdf(page: 2, totalPages: total)
                == ReaderPageMap.pdf(totalPages: total).title(forFraction: fraction))
    }
}
