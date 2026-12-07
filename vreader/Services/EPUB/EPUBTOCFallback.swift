import Foundation
import OSLog

/// Derives chapter entries from XHTML when the EPUB has no authored TOC.
enum EPUBTOCFallback {
    struct Chapter: Sendable {
        let title: String
        let href: String
    }

    private static let logger = Logger(subsystem: "com.vreader.app", category: "EPUBTOC")

    static func chapters(in spine: [EPUBSpineItem], parser: EPUBParser) async -> [Chapter] {
        var spineByPath: [String: String] = [:]
        for item in spine {
            spineByPath[item.href.removingPercentEncoding ?? item.href] = item.href
        }
        var denseContents: [Chapter] = []
        var headings: [Chapter] = []
        for item in spine {
            guard !Task.isCancelled else { return [] }
            let document: Document
            do {
                let path = item.href.removingPercentEncoding ?? item.href
                let html = try await parser.contentForSpineItem(href: path)
                guard let parsed = Document.parse(html) else { continue }
                document = parsed
            } catch {
                logger.debug("Could not read spine document for TOC: \(error)")
                continue
            }

            let links = document.links.compactMap { link -> Chapter? in
                guard !link.title.isEmpty,
                      let target = resolve(link.href, from: item.href, spineByPath: spineByPath) else {
                    return nil
                }
                return Chapter(title: link.title, href: target)
            }
            if links.count > document.links.count / 2 {
                if document.isNamedContents { return links }
                // Require multiple distinct destinations and at least half the body's
                // visible text in cross-spine links to distinguish a list from prose.
                let linkedCharacters = links.reduce(0) { $0 + $1.title.count }
                if denseContents.isEmpty, Set(links.map(\.href)).count >= 2,
                   linkedCharacters * 2 >= document.bodyCharacters {
                    denseContents = links
                }
            }
            if let heading = document.openingHeading {
                headings.append(Chapter(title: heading, href: item.href))
            }
        }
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

        static func parse(_ html: String) -> Document? {
            let document = Document()
            // The parser has already decoded the bytes. Feed XMLParser UTF-8
            // with a matching encoding declaration.
            let utf8 = html.replacingOccurrences(
                of: #"^\s*<\?xml\b[^?]*\?>"#, with: "", options: .regularExpression
            )
            let parser = XMLParser(data: Data(utf8.utf8))
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = document
            return parser.parse() ? document : nil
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
                anchorHref = attributes["href"]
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
                    links.append(Chapter(title: Self.normalized(anchorText), href: href))
                    anchorHref = nil
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard ignoredDepth == 0 else { return }
            if insideTitle { title += string }
            guard bodyStarted else { return }
            if anchorHref != nil { anchorText += string }
            if insideHeading { heading += string }
            let text = Self.normalized(string)
            bodyCharacters += text.count
            if !insideHeading, !text.isEmpty { precedingText = true }
        }

        private static func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }
}
