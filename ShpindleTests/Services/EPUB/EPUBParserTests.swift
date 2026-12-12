// Purpose: Regression tests for URL prefix consistency after EPUBParser.open().
// Verifies the critical invariant: resourceBaseURL().path must have
// extractedRootURL().path as a prefix — this is what WKWebView checks
// when deciding whether to allow loading a resource.
//
// Bug context: WKWebView blocked EPUB content because extractedRootURL()
// returned /private/var/mobile/... while resourceBaseURL() returned
// /var/mobile/... due to .standardizedFileURL resolving symlinks inconsistently.
//
// @coordinates-with: EPUBParser.swift, EPUBParserProtocol.swift, ZIPReaderTests.swift

import Testing
import CryptoKit
import Foundation
@testable import Shpindle

// MARK: - Multi-file ZIP Builder

/// Builds a minimal valid ZIP archive with multiple stored (uncompressed) entries.
/// Reuses the little-endian Data helpers from ZIPReaderTests pattern.
private struct ZIPBuilder {
    struct Entry {
        let path: String
        let content: Data
    }

    /// Creates a ZIP file on disk containing all given entries.
    static func createZIP(entries: [Entry]) throws -> URL {
        var archive = Data()
        var localHeaderOffsets: [Int] = []

        // Write Local File Header + data for each entry
        for entry in entries {
            let nameData = Data(entry.path.utf8)
            localHeaderOffsets.append(archive.count)
            archive.append(buildLocalFileHeader(nameData: nameData, content: entry.content))
            archive.append(nameData)
            archive.append(entry.content)
        }

        // Write Central Directory
        let cdOffset = archive.count
        for (i, entry) in entries.enumerated() {
            let nameData = Data(entry.path.utf8)
            archive.append(buildCentralDirectoryEntry(
                nameData: nameData,
                content: entry.content,
                localHeaderOffset: UInt32(localHeaderOffsets[i])
            ))
            archive.append(nameData)
        }
        let cdSize = archive.count - cdOffset

        // Write End of Central Directory
        archive.append(buildEOCD(
            entryCount: UInt16(entries.count),
            cdSize: UInt32(cdSize),
            cdOffset: UInt32(cdOffset)
        ))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epub-test-\(UUID().uuidString).epub")
        try archive.write(to: url)
        return url
    }

    private static func buildLocalFileHeader(nameData: Data, content: Data) -> Data {
        var h = Data()
        h.appendUInt32LE(0x04034b50)
        h.appendUInt16LE(20)
        h.appendUInt16LE(0)
        h.appendUInt16LE(0)  // stored
        h.appendUInt16LE(0)
        h.appendUInt16LE(0)
        h.appendUInt32LE(0)  // crc32 (ignored)
        h.appendUInt32LE(UInt32(content.count))
        h.appendUInt32LE(UInt32(content.count))
        h.appendUInt16LE(UInt16(nameData.count))
        h.appendUInt16LE(0)
        return h
    }

    private static func buildCentralDirectoryEntry(
        nameData: Data,
        content: Data,
        localHeaderOffset: UInt32
    ) -> Data {
        var e = Data()
        e.appendUInt32LE(0x02014b50)
        e.appendUInt16LE(20)
        e.appendUInt16LE(20)
        e.appendUInt16LE(0)
        e.appendUInt16LE(0)  // stored
        e.appendUInt16LE(0)
        e.appendUInt16LE(0)
        e.appendUInt32LE(0)  // crc32
        e.appendUInt32LE(UInt32(content.count))
        e.appendUInt32LE(UInt32(content.count))
        e.appendUInt16LE(UInt16(nameData.count))
        e.appendUInt16LE(0)
        e.appendUInt16LE(0)
        e.appendUInt16LE(0)
        e.appendUInt16LE(0)
        e.appendUInt32LE(0)
        e.appendUInt32LE(localHeaderOffset)
        return e
    }

    private static func buildEOCD(entryCount: UInt16, cdSize: UInt32, cdOffset: UInt32) -> Data {
        var e = Data()
        e.appendUInt32LE(0x06054b50)
        e.appendUInt16LE(0)
        e.appendUInt16LE(0)
        e.appendUInt16LE(entryCount)
        e.appendUInt16LE(entryCount)
        e.appendUInt32LE(cdSize)
        e.appendUInt32LE(cdOffset)
        e.appendUInt16LE(0)
        return e
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }
    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}

// MARK: - EPUB Template Builders

/// Builds minimal valid EPUB XML files.
private enum EPUBTemplate {

    static func containerXML(opfPath: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="\(opfPath)" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """.utf8)
    }

    /// Builds a minimal OPF with one or more spine items.
    /// `hrefs` are relative to the OPF directory.
    static func contentOPF(title: String = "Test Book", hrefs: [String]) -> Data {
        var manifestItems = ""
        var spineItems = ""
        for (i, href) in hrefs.enumerated() {
            let id = "item\(i)"
            manifestItems += """
                <item id="\(id)" href="\(href)" media-type="application/xhtml+xml"/>\n
            """
            spineItems += "    <itemref idref=\"\(id)\"/>\n"
        }
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title>
          </metadata>
          <manifest>
            \(manifestItems)
          </manifest>
          <spine>
            \(spineItems)
          </spine>
        </package>
        """.utf8)
    }

    static func minimalXHTML(title: String = "Chapter") -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
          <head><title>\(title)</title></head>
          <body><p>Content of \(title)</p></body>
        </html>
        """.utf8)
    }
}

// MARK: - URL Prefix Consistency Tests

@Suite("EPUBParser - URL Prefix Consistency")
struct EPUBParserURLPrefixTests {

    // MARK: - OPF at root level

    @Test("resourceBaseURL has extractedRootURL as prefix when OPF is at root")
    func rootLevelOPFPrefixConsistency() async throws {
        // OPF at root: container.xml points to "content.opf"
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "content.opf")),
            .init(path: "content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["chapter.xhtml"])),
            .init(path: "chapter.xhtml",
                  content: EPUBTemplate.minimalXHTML(title: "Chapter 1")),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        defer { Task { await parser.close() } }

        let rootURL = try await parser.extractedRootURL()
        let baseURL = try await parser.resourceBaseURL()

        // Critical invariant: WKWebView requires this
        #expect(
            baseURL.path.hasPrefix(rootURL.path),
            "resourceBaseURL \(baseURL.path) must have extractedRootURL \(rootURL.path) as prefix"
        )

        // Also verify spine item content URL has the prefix
        let firstHref = metadata.spineItems[0].href
        let contentURL = baseURL.appendingPathComponent(firstHref)
        #expect(
            contentURL.path.hasPrefix(rootURL.path),
            "content URL \(contentURL.path) must have extractedRootURL \(rootURL.path) as prefix"
        )
    }

    // MARK: - OPF in subdirectory (typical EPUB layout)

    @Test("resourceBaseURL has extractedRootURL as prefix when OPF is in OEBPS/")
    func subdirectoryOPFPrefixConsistency() async throws {
        // Typical layout: OEBPS/content.opf
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "OEBPS/content.opf")),
            .init(path: "OEBPS/content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["chapter1.xhtml", "chapter2.xhtml"])),
            .init(path: "OEBPS/chapter1.xhtml",
                  content: EPUBTemplate.minimalXHTML(title: "Chapter 1")),
            .init(path: "OEBPS/chapter2.xhtml",
                  content: EPUBTemplate.minimalXHTML(title: "Chapter 2")),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        defer { Task { await parser.close() } }

        let rootURL = try await parser.extractedRootURL()
        let baseURL = try await parser.resourceBaseURL()

        #expect(
            baseURL.path.hasPrefix(rootURL.path),
            "resourceBaseURL \(baseURL.path) must have extractedRootURL \(rootURL.path) as prefix"
        )

        // Verify all spine items produce valid prefixed content URLs
        for item in metadata.spineItems {
            let contentURL = baseURL.appendingPathComponent(item.href)
            #expect(
                contentURL.path.hasPrefix(rootURL.path),
                "content URL for \(item.href) (\(contentURL.path)) must have extractedRootURL \(rootURL.path) as prefix"
            )
        }
    }

    // MARK: - Deeply nested OPF

    @Test("resourceBaseURL has extractedRootURL as prefix with deeply nested OPF")
    func deeplyNestedOPFPrefixConsistency() async throws {
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "a/b/c/content.opf")),
            .init(path: "a/b/c/content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["ch.xhtml"])),
            .init(path: "a/b/c/ch.xhtml",
                  content: EPUBTemplate.minimalXHTML()),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        _ = try await parser.open(url: epubURL)
        defer { Task { await parser.close() } }

        let rootURL = try await parser.extractedRootURL()
        let baseURL = try await parser.resourceBaseURL()

        #expect(
            baseURL.path.hasPrefix(rootURL.path),
            "resourceBaseURL \(baseURL.path) must have extractedRootURL \(rootURL.path) as prefix"
        )

        // baseURL should be the OPF directory: extractedRoot/a/b/c/
        #expect(baseURL.path.contains("/a/b/c"))
    }

    // MARK: - Consistent URL scheme (no /private/var vs /var mismatch)

    @Test("extractedRootURL and resourceBaseURL share same URL scheme and prefix")
    func noPrivateVarMismatch() async throws {
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "OEBPS/content.opf")),
            .init(path: "OEBPS/content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["ch.xhtml"])),
            .init(path: "OEBPS/ch.xhtml",
                  content: EPUBTemplate.minimalXHTML()),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        _ = try await parser.open(url: epubURL)
        defer { Task { await parser.close() } }

        let rootURL = try await parser.extractedRootURL()
        let baseURL = try await parser.resourceBaseURL()

        // Both paths must start with the same directory component —
        // if one resolves /private/var and the other /var, this fails.
        let rootComponents = rootURL.pathComponents
        let baseComponents = baseURL.pathComponents

        // The first N components of baseURL must match rootURL exactly
        for i in 0..<rootComponents.count {
            #expect(
                baseComponents[i] == rootComponents[i],
                "Path component mismatch at index \(i): '\(baseComponents[i])' vs '\(rootComponents[i])'"
            )
        }
    }

    // MARK: - Content retrieval uses consistent paths

    @Test("contentForSpineItem resolves within extractedRootURL")
    func contentRetrievalUsesConsistentPaths() async throws {
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "OEBPS/content.opf")),
            .init(path: "OEBPS/content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["ch.xhtml"])),
            .init(path: "OEBPS/ch.xhtml",
                  content: EPUBTemplate.minimalXHTML(title: "Test Chapter")),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        defer { Task { await parser.close() } }

        // contentForSpineItem should succeed — it would fail if
        // internal path resolution had /private/var vs /var mismatch
        let content = try await parser.contentForSpineItem(href: metadata.spineItems[0].href)
        #expect(content.contains("Test Chapter"))
    }

    // MARK: - Cleanup

    @Test("close preserves persistent cache directory")
    func closePreservesCacheDir() async throws {
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "content.opf")),
            .init(path: "content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["ch.xhtml"])),
            .init(path: "ch.xhtml",
                  content: EPUBTemplate.minimalXHTML()),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        _ = try await parser.open(url: epubURL)

        let rootURL = try await parser.extractedRootURL()
        #expect(FileManager.default.fileExists(atPath: rootURL.path))

        await parser.close()

        // PERF: Cache is now persistent — directory should STILL exist after close
        #expect(FileManager.default.fileExists(atPath: rootURL.path),
                "Persistent cache should survive close()")
        // Clean up test cache
        try? FileManager.default.removeItem(at: rootURL)
    }
}

// MARK: - EPUB TOC Title Resolution (bug #74)

@Suite("EPUBParser - Nav/NCX TOC Titles")
struct EPUBNavTOCTests {

    /// EPUB 3 with nav.xhtml — should extract real chapter titles.
    @Test func epub3NavTitlesExtracted() async throws {
        let navXHTML = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body>
        <nav epub:type="toc">
          <ol>
            <li><a href="ch1.xhtml">Chapter One: The Beginning</a></li>
            <li><a href="ch2.xhtml">Chapter Two: The Middle</a></li>
          </ol>
        </nav>
        </body>
        </html>
        """.utf8)

        let opfWithNav = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Test</dc:title>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """.utf8)

        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "content.opf")),
            .init(path: "content.opf", content: opfWithNav),
            .init(path: "nav.xhtml", content: navXHTML),
            .init(path: "ch1.xhtml", content: EPUBTemplate.minimalXHTML(title: "Ch1")),
            .init(path: "ch2.xhtml", content: EPUBTemplate.minimalXHTML(title: "Ch2")),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        await parser.close()

        #expect(metadata.spineItems.count == 2)
        #expect(metadata.spineItems[0].title == "Chapter One: The Beginning")
        #expect(metadata.spineItems[1].title == "Chapter Two: The Middle")
    }

    /// EPUB without nav or NCX — should fall back to "Section N".
    @Test func fallbackToSectionNumberWithoutNav() async throws {
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "content.opf")),
            .init(path: "content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["ch.xhtml"])),
            .init(path: "ch.xhtml",
                  content: EPUBTemplate.minimalXHTML()),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        await parser.close()

        #expect(metadata.spineItems[0].title == "Section 1")
    }

    /// withResolvedTitles replaces spine titles from nav data.
    @Test func withResolvedTitlesAppliesNavTitles() {
        let metadata = EPUBMetadata(
            title: "Book", author: nil, language: nil,
            readingDirection: .ltr, layout: .reflowable,
            spineItems: [
                EPUBSpineItem(id: "ch1", href: "ch1.xhtml", title: "Section 1", index: 0),
                EPUBSpineItem(id: "ch2", href: "ch2.xhtml", title: "Section 2", index: 1),
            ]
        )
        let navTitles = ["ch1.xhtml": "Prologue", "ch2.xhtml": "Chapter 1"]
        let resolved = metadata.withResolvedTitles(navTitles)

        #expect(resolved.spineItems[0].title == "Prologue")
        #expect(resolved.spineItems[1].title == "Chapter 1")
    }

    /// CJK chapter titles are preserved.
    @Test func cjkTitlesPreserved() {
        let metadata = EPUBMetadata(
            title: "书", author: nil, language: nil,
            readingDirection: .ltr, layout: .reflowable,
            spineItems: [
                EPUBSpineItem(id: "ch1", href: "ch1.xhtml", title: "Section 1", index: 0),
            ]
        )
        let resolved = metadata.withResolvedTitles(["ch1.xhtml": "第一章 开始"])
        #expect(resolved.spineItems[0].title == "第一章 开始")
    }
}

// MARK: - Cover Image Integration (WI-1)

@Suite("EPUBParser - Cover Image Integration")
struct EPUBCoverIntegrationTests {

    @Test("Full EPUB open — coverImageHref set correctly for OPF in subdirectory")
    func fullEPUBWithCoverInSubdirectory() async throws {
        let opfData = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Cover Test Book</dc:title>
          </metadata>
          <manifest>
            <item id="cover" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
            <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
          </spine>
        </package>
        """.utf8)

        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "OEBPS/content.opf")),
            .init(path: "OEBPS/content.opf", content: opfData),
            .init(path: "OEBPS/chapter1.xhtml",
                  content: EPUBTemplate.minimalXHTML(title: "Ch1")),
            .init(path: "OEBPS/Images/cover.jpg",
                  content: Data([0xFF, 0xD8, 0xFF])),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        await parser.close()

        #expect(metadata.coverImageHref == "Images/cover.jpg")
    }

    @Test("EPUB without cover — coverImageHref is nil after open")
    func fullEPUBWithoutCover() async throws {
        let epubURL = try ZIPBuilder.createZIP(entries: [
            .init(path: "META-INF/container.xml",
                  content: EPUBTemplate.containerXML(opfPath: "content.opf")),
            .init(path: "content.opf",
                  content: EPUBTemplate.contentOPF(hrefs: ["ch.xhtml"])),
            .init(path: "ch.xhtml",
                  content: EPUBTemplate.minimalXHTML()),
        ])
        defer { try? FileManager.default.removeItem(at: epubURL) }

        let parser = EPUBParser()
        let metadata = try await parser.open(url: epubURL)
        await parser.close()

        #expect(metadata.coverImageHref == nil)
    }
}

@Suite("EPUB TOC fallback")
struct EPUBTOCFallbackTests {
    @Test(arguments: ["Contents", "Overview"])
    func prefersContentsLinksOverHeadings(title: String) async throws {
        let result = try await build(
            frontTitle: title,
            front: """
            <h1>Intro</h1>
            <a href="../text/one.xhtml#start"><em>The</em> Beginning</a>
            <a href="../text/two.xhtml">The End</a>
            <a href="https://example.org">Publisher</a>
            """,
            one: "<h1 id=\"start\">Heading One</h1>",
            two: "<h2>Heading Two</h2>"
        )
        #expect(result.entries.map(\.title) == ["The Beginning", "The End"])
        #expect(result.entries.map(\.locator.href) == ["text/one.xhtml#start", "text/two.xhtml"])
        #expect(result.spineHrefs == ["front/index.xhtml", "text/one.xhtml", "text/two.xhtml"])
    }

    @Test func namedContentsCanHaveOneLinkAndIntroductoryProse() async throws {
        let result = try await build(
            front: """
            <h1>  Table of Contents  </h1>
            <p>This chapter list contains only one chapter in this edition of the book.</p>
            <a href="../text/one.xhtml">Start here</a>
            """,
            one: "<h1>Heading One</h1>",
            two: "<p>End matter</p>"
        )
        #expect(result.entries.map(\.title) == ["Start here"])
    }

    @Test func usesOpeningHeadingsWhenLinksDoNotPointMostlyToSpine() async throws {
        let result = try await build(
            frontTitle: "Table of Contents",
            front: """
            <a href="../text/one.xhtml">One</a>
            <a href="#credits">Credits</a>
            <a href="https://example.org">Publisher</a>
            <h2>Later subtitle</h2>
            """,
            one: "<section><h1>第一章 &amp; <em>Prelude</em></h1><p>Text</p></section>",
            two: "<h2>Opening subtitle</h2>"
        )
        #expect(result.entries.map(\.title) == ["第一章 & Prelude", "Opening subtitle"])
        #expect(result.entries.map(\.locator.href) == ["text/one.xhtml", "text/two.xhtml"])
    }

    @Test func usesSpineWhenNoOpeningHeadingsExist() async throws {
        let result = try await build(front: "<p>Front matter</p>", one: "<p>One</p>", two: "<p>Two</p>")
        #expect(result.entries.map(\.title) == ["Section 1", "Section 2", "Section 3"])
        #expect(result.entries.compactMap(\.locator.href) == result.spineHrefs)
    }

    @Test func preservesAuthoredTOC() async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: "<a href=\"../text/one.xhtml\">Fallback</a>",
            one: "<h1>Heading One</h1>",
            two: "<h2>Heading Two</h2>",
            nav: "<li><a href=\"text/two.xhtml\">Authored chapter</a></li>"
        )
        #expect(result.entries.map(\.title) == ["Authored chapter"])
        #expect(result.entries.map(\.locator.href) == ["text/two.xhtml"])
    }

    @Test func repairsNamedEntitiesAndVoidTags() async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: """
            <br><a href="../text/one.xhtml#caf%C3%A9">Part&nbsp;One</a>
            <img src="cover.jpg"><a href="../text/two.xhtml">Part &eacute;lan</a>
            """,
            one: "<p>One</p>", two: "<p>Two</p>"
        )
        #expect(result.entries.map(\.title) == ["Part One", "Part élan"])
        #expect(result.entries.first?.locator.epubFragment == "café")
    }

    @Test func keepsCompletedHeadingsFromMalformedDocuments() async throws {
        let result = try await build(
            front: "<p>Front matter</p>",
            one: "<h1>Recovered heading</h1><p><em>Unclosed markup</p>",
            two: "<p>Text</p>"
        )
        #expect(result.entries.map(\.title) == ["Recovered heading"])
    }

    @Test func picksLargestNamedContentsCandidateAndDeduplicatesTargets() async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: "<a href='../text/one.xhtml'>Mini contents</a>",
            one: """
            <h1>Contents</h1>
            <a href="two.xhtml#one">First</a><a href="two.xhtml#one">First</a>
            <a href="two.xhtml#two">Second</a>
            <a href="two.xhtml">Whole file</a><a href="two.xhtml">Another label</a>
            """,
            two: "<p>Text</p>"
        )
        #expect(result.entries.map(\.title) == ["First", "Second", "Whole file"])
    }

    @Test func ignoresSingleTargetLinkDensePageAndContentsHeading() async throws {
        let result = try await build(
            front: "<h1>Contents</h1><a href='#local'>Credits</a>",
            one: """
            <p><a href="two.xhtml">A long reference repeated in the prose</a>
            <a href="two.xhtml">Another reference to the same place</a></p>
            """,
            two: "<h1>Café</h1>", latin1: true
        )
        #expect(result.entries.map(\.title) == ["Café"])
    }

    @Test func skipsOversizedSpineDocument() async throws {
        let result = try await build(
            front: "<p>Front matter</p>",
            one: "<h1>Oversized</h1><p>" + String(repeating: "x", count: 2 * 1024 * 1024) + "</p>",
            two: "<h2>Small chapter</h2>"
        )
        #expect(result.entries.map(\.title) == ["Small chapter"])
    }

    @Test(arguments: ["Front matter", "Contents"])
    func picksLargerDenseContentsCandidate(frontTitle: String) async throws {
        let result = try await build(
            frontTitle: frontTitle,
            front: """
            <a href="../text/two.xhtml#first">Mini First</a>
            <a href="../text/two.xhtml#second">Mini Second</a>
            """,
            one: """
            <a href="two.xhtml#first">First</a>
            <a href="two.xhtml#second">Second</a>
            <a href="two.xhtml#third">Third</a>
            """,
            two: "<p>Text</p>"
        )
        #expect(result.entries.map(\.title) == ["First", "Second", "Third"])
    }

    @Test func resolvesEncodedAndUnicodeResourcePaths() async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: """
            <a href="../text/caf%C3%A9%20one.xhtml">Encoded</a>
            <a href="../text/café one.xhtml#été">Unicode</a>
            """,
            one: "<p>One</p>", two: "<p>Two</p>",
            oneHref: "text/caf%C3%A9%20one.xhtml"
        )
        #expect(result.entries.map(\.title) == ["Encoded", "Unicode"])
        #expect(result.entries.first?.locator.href == "text/caf%C3%A9%20one.xhtml")
        #expect(result.entries.last?.locator.epubFragment == "été")
    }

    @Test func stopsScanningAtTheSpineLimit() async throws {
        let result = try await build(
            front: "<h1>First heading</h1>", one: "<p>Text</p>", two: "<p>Text</p>",
            extraSpineCount: 126
        )
        #expect(result.spineHrefs.count == 129)
        #expect(result.entries.map(\.title) == ["First heading"])
    }

    @Test func reusesFallbackForTheSameFingerprint() async throws {
        let result = try await build(
            front: "<h1>Cached heading</h1>", one: "<p>Text</p>", two: "<p>Text</p>"
        )
        let fingerprint = try #require(result.entries.first?.locator.bookFingerprint)
        let unavailableURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cached = await ReaderTOCFactory.buildTOCDetailed(
            format: "epub", fileURL: unavailableURL, fingerprint: fingerprint
        )
        #expect(cached.entries == result.entries)
        #expect(cached.spineHrefs == result.spineHrefs)
    }

    @Test func chapterIndexUsesExactFragmentOrFirstEntryInCurrentDocument() async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: """
            <a href="../text/one.xhtml#first">First</a><a href="../text/one.xhtml#second">Second</a>
            """,
            one: "<p>Text</p>", two: "<p>Later</p>"
        )
        let first = try #require(result.entries.first)
        let second = try #require(result.entries.last)
        let locator = Locator(bookFingerprint: first.locator.bookFingerprint, href: "text/one.xhtml",
                              progression: 0.75, totalProgression: nil, cfi: nil, page: nil,
                              charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                              textQuote: nil, textContextBefore: nil, textContextAfter: nil)
        #expect(TOCChapterProgress.epubChapterIndex(
            at: locator, entries: result.entries, spineHrefs: result.spineHrefs
        ) == 0)
        #expect(TOCChapterProgress.epubChapterIndex(
            at: second.locator, entries: result.entries, spineHrefs: result.spineHrefs
        ) == 1)
    }

    @Test(arguments: ["<br></br><hr></hr>", "<IMG alt='a > b'></IMG><br />"])
    func acceptsVoidElementsWithEndTags(markup: String) async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: markup + "<a href='../text/one.xhtml'>After void elements</a>",
            one: "<p>One</p>", two: "<p>Two</p>"
        )
        #expect(result.entries.map(\.title) == ["After void elements"])
    }

    @Test func repairsVeryLongTags() async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: "<img alt='cover' " + String(repeating: " ", count: 1_500_000)
                + "><a href='../text/one.xhtml'>After long tag</a>",
            one: "<p>One</p>", two: "<p>Two</p>"
        )
        #expect(result.entries.map(\.title) == ["After long tag"])
    }

    @Test(arguments: [
        "<!doctype html>",
        "<!DOCTYPE html [<!ENTITY a 'aaaaaaaaaa'><!ENTITY b '&a;&a;&a;&a;&a;&a;&a;&a;'>]>",
    ])
    func dropsDoctypeWithoutExpandingItsEntities(prolog: String) async throws {
        let result = try await build(
            frontTitle: "Contents",
            front: "<a href='../text/one.xhtml'>&b;</a>",
            one: "<p>One</p>", two: "<p>Two</p>", frontProlog: prolog
        )
        #expect(result.entries.map(\.title) == ["&b;"])
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["<!DOCTYPE ", "<!DOCTYPE [", "<br \"'", "<!--", "&"])
    func repairStaysLinearOnHostileMarkup(unit: String) async throws {
        let hostile = String(repeating: unit, count: 1024 * 1024 / unit.utf8.count)
        let result = try await build(front: hostile, one: "<h1>Survivor</h1>", two: "<p>Text</p>")
        #expect(result.entries.map(\.title) == ["Survivor"])
    }

    private func build(
        frontTitle: String = "Front matter", front: String, one: String, two: String, nav: String = "",
        latin1: Bool = false, oneHref: String = "text/one.xhtml", extraSpineCount: Int = 0,
        frontProlog: String = ""
    ) async throws -> ReaderTOCFactory.DetailedResult {
        let extras = (0..<extraSpineCount).map { "text/extra-\($0).xhtml" }
        let hrefs = ["front/index.xhtml", oneHref, "text/two.xhtml"] + extras
        var opf = String(decoding: EPUBTemplate.contentOPF(hrefs: hrefs), as: UTF8.self)
        opf = opf.replacingOccurrences(
            of: "<manifest>",
            with: "<manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("toc-\(UUID()).epub")
        let twoXHTML = xhtml("Two", two)
        var twoData = twoXHTML
        if latin1 {
            let declaration = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>"
            let text = declaration + String(decoding: twoXHTML, as: UTF8.self)
            twoData = try #require(text.data(using: .isoLatin1))
        }

        var entries: [ZIPWriter.Entry] = [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: EPUBTemplate.containerXML(opfPath: "OPS/book.opf")),
            .init(name: "OPS/book.opf", data: Data(opf.utf8)),
            .init(name: "OPS/nav.xhtml", data: xhtml("Navigation", "<nav epub:type=\"toc\"><ol>\(nav)</ol></nav>")),
            .init(name: "OPS/\(hrefs[0])", data: Data(frontProlog.utf8) + xhtml(frontTitle, front)),
            .init(name: "OPS/\(oneHref.removingPercentEncoding ?? oneHref)", data: xhtml("One", one)),
            .init(name: "OPS/\(hrefs[2])", data: twoData),
        ]
        for (index, href) in extras.enumerated() {
            let body = index == extras.count - 1 ? "<h1>Beyond the scan limit</h1>" : "<p>Text</p>"
            entries.append(.init(name: "OPS/\(href)", data: xhtml("Extra", body)))
        }
        let archive = try ZIPWriter.createArchive(entries: entries)
        try archive.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let fingerprint = DocumentFingerprint(
            contentSHA256: SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined(),
            fileByteCount: Int64(archive.count), format: .epub
        )
        return await ReaderTOCFactory.buildTOCDetailed(format: "epub", fileURL: url, fingerprint: fingerprint)
    }

    private func xhtml(_ title: String, _ body: String) -> Data {
        Data("""
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>\(title)</title></head><body>\(body)</body>
        </html>
        """.utf8)
    }
}
