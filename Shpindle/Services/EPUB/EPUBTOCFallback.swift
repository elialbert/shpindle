import Foundation
import OSLog

/// Derives chapter entries from XHTML when the EPUB has no authored TOC.
enum EPUBTOCFallback {
    struct Chapter: Sendable {
        let title: String
        let href: String
    }

    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "EPUBTOC")

    static let maximumDocumentBytes = 2 * 1024 * 1024
    static let maximumSpineDocuments = 128
    private static let maximumLinks = 512

    static func chapters(in spine: [EPUBSpineItem], parser: EPUBParser) async -> [Chapter] {
        var spineByPath: [String: String] = [:]
        for item in spine {
            spineByPath[item.href.removingPercentEncoding ?? item.href] = item.href
        }
        var namedContents: [Chapter] = []
        var denseContents: [Chapter] = []
        var headings: [Chapter] = []
        for item in spine.prefix(maximumSpineDocuments) {
            guard !Task.isCancelled else { return [] }
            let document: Document
            do {
                let data = try await parser.boundedTOCContent(
                    href: item.href, maximumBytes: maximumDocumentBytes
                )
                guard let parsed = Document.parse(data) else { continue }
                document = parsed
            } catch {
                logger.debug("Could not read spine document for TOC: \(error)")
                continue
            }

            let resolved = document.links.compactMap { link -> Chapter? in
                guard !link.title.isEmpty,
                      let target = resolve(link.href, from: item.href, spineByPath: spineByPath) else {
                    return nil
                }
                return Chapter(title: link.title, href: target)
            }
            if !document.exceededLinkLimit, resolved.count > document.links.count / 2 {
                var seen: Set<String> = []
                let links = resolved.filter { seen.insert($0.href).inserted }
                if document.isNamedContents {
                    if links.count > namedContents.count { namedContents = links }
                } else if links.count >= 2, links.count > denseContents.count {
                    // Require at least half the body's visible text in distinct links.
                    let linkedCharacters = links.reduce(0) { count, link in
                        count + link.title.unicodeScalars.count(where: { !$0.properties.isWhitespace })
                    }
                    if linkedCharacters * 2 >= document.bodyCharacters { denseContents = links }
                }
            }
            if let heading = document.openingHeading, !document.isNamedContents {
                headings.append(Chapter(title: heading, href: item.href))
            }
        }
        if !namedContents.isEmpty, namedContents.count >= denseContents.count { return namedContents }
        return denseContents.isEmpty ? headings : denseContents
    }

    private static func resolve(
        _ href: String, from source: String, spineByPath: [String: String]
    ) -> String? {
        let reference = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.hasPrefix("//"),
              let relative = URLComponents(string: reference),
              relative.scheme == nil, relative.host == nil, relative.query == nil else { return nil }

        // Resolve paths in the OPF's directory without loading any URL.
        var base = URLComponents()
        base.scheme = "https"
        base.host = "epub.invalid"
        base.path = "/" + (source.removingPercentEncoding ?? source)
        guard let baseURL = base.url,
              let url = relative.url(relativeTo: baseURL)?.absoluteURL,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let target = spineByPath[String(components.path.dropFirst())],
              target != source else { return nil }
        if let fragment = components.percentEncodedFragment, !fragment.isEmpty {
            return target + "#" + fragment
        }
        return target
    }

    private final class Document: NSObject, XMLParserDelegate {
        var links: [Chapter] = []
        var exceededLinkLimit = false
        var openingHeading: String?
        var bodyCharacters = 0
        private var bodyStarted = false
        private var precedingText = false
        private var title = ""
        private var insideTitle = false
        private var insideHeading = false
        private var heading = ""
        private var anchorHref: String?
        private var anchorText = ""
        private var ignoredDepth = 0

        var isNamedContents: Bool {
            [title, openingHeading ?? ""].contains {
                ["contents", "table of contents"].contains(Self.normalized($0).lowercased())
            }
        }

        static func parse(_ data: Data) -> Document? {
            guard let html = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1),
                  let repaired = EPUBXHTMLRepair.repair(html, maximumBytes: maximumDocumentBytes) else {
                return nil
            }
            let document = Document()
            let parser = XMLParser(data: repaired)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = document
            // A malformed tail can still leave completed headings and anchors.
            _ = parser.parse()
            return document
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String,
            namespaceURI: String?, qualifiedName: String?, attributes: [String: String]
        ) {
            if ignoredDepth > 0 || ["script", "style", "template"].contains(elementName) {
                ignoredDepth += 1
                return
            }
            switch elementName {
            case "title" where !bodyStarted:
                insideTitle = true
            case "body":
                bodyStarted = true
            case "h1", "h2":
                if bodyStarted, !precedingText, openingHeading == nil {
                    insideHeading = true
                    heading = ""
                }
            case "a" where bodyStarted:
                anchorHref = attributes["href"].flatMap { $0.utf8.count <= 4096 ? $0 : nil }
                anchorText = ""
            default:
                break
            }
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String,
            namespaceURI: String?, qualifiedName: String?
        ) {
            if ignoredDepth > 0 {
                ignoredDepth -= 1
                return
            }
            switch elementName {
            case "title":
                insideTitle = false
            case "body":
                bodyStarted = false
            case "h1", "h2":
                if insideHeading {
                    let text = Self.normalized(heading)
                    if !text.isEmpty { openingHeading = text }
                    insideHeading = false
                }
            case "a":
                if let href = anchorHref {
                    if links.count < EPUBTOCFallback.maximumLinks {
                        links.append(Chapter(title: Self.normalized(anchorText), href: href))
                    } else {
                        exceededLinkLimit = true
                    }
                    anchorHref = nil
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard ignoredDepth == 0 else { return }
            if insideTitle { Self.appendLabel(string, to: &title) }
            guard bodyStarted else { return }
            if anchorHref != nil { Self.appendLabel(string, to: &anchorText) }
            if insideHeading { Self.appendLabel(string, to: &heading) }
            let visibleCharacters = string.unicodeScalars.count(where: { !$0.properties.isWhitespace })
            bodyCharacters += visibleCharacters
            if !insideHeading, visibleCharacters > 0 { precedingText = true }
        }

        private static func appendLabel(_ text: String, to label: inout String) {
            let remaining = 1024 - label.unicodeScalars.count
            if remaining > 0 { label.unicodeScalars.append(contentsOf: text.unicodeScalars.prefix(remaining)) }
        }

        private static func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }
}
