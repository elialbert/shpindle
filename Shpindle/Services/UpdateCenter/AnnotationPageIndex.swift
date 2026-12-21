// Purpose: Task 0248 — the page map an Updates conversation labels a note with, without
// opening the reader UI. EPUB: the reader's own per-book `ReaderPageMapCache` file when it is
// there, else the book is opened with Readium (no navigator, no WebKit) and the map built by
// the reader's own `ReaderPageMapBuilder`, then stored in that same cache so the reader and
// the next conversation get it for free. PDF: the page count, read off the main thread.
//
// Key decisions:
// - Only the conversation view asks for this; the Updates list never does (it stays as fast
//   as before: no page map is built or read on its path).
// - One build per book at a time: a second ask while one runs waits for it.
// - Resource spans (for notes with no book-wide fraction) are a small sidecar cache next to
//   the map; they come from the same positions the map is built from.
//
// @coordinates-with: UpdateConversation.swift, UpdateConversationView.swift,
//   ReadiumEPUBHost+PageMap.swift, ReaderPageMap.swift
#if canImport(UIKit)
import Foundation
import PDFKit
@preconcurrency import ReadiumShared
@preconcurrency import ReadiumStreamer

@MainActor
enum AnnotationPageIndex {
    struct EPUBIndex: Sendable, Equatable {
        let map: ReaderPageMap
        /// Nil when only the reader's map was cached (enough for notes with a fraction).
        let spans: ReaderResourceSpans?
    }

    private static var inFlight: [String: Task<EPUBIndex?, Never>] = [:]

    // MARK: EPUB

    /// The cached map (and spans, when cached). Never opens the book.
    static func cachedEPUB(key: String) async -> EPUBIndex? {
        await Task.detached(priority: .utility) {
            guard let map = ReaderPageMapCache.load(key: key) else { return nil }
            return EPUBIndex(map: map, spans: ResourceSpansCache.load(key: key))
        }.value
    }

    /// Opens the book with Readium and builds map and spans, storing both. Nil when the book
    /// can't be opened or has no positions.
    static func buildEPUB(fileURL: URL, key: String) async -> EPUBIndex? {
        if let running = inFlight[key] { return await running.value }
        let task = Task<EPUBIndex?, Never> { @MainActor in
            guard let publication = await open(fileURL) else { return nil }
            defer { publication.close() }
            guard let map = await ReaderPageMapBuilder.build(from: publication) else { return nil }
            var spans: ReaderResourceSpans?
            if case .success(let byResource) = await publication.positionsByReadingOrder() {
                spans = ReaderResourceSpans(resources: zip(publication.readingOrder, byResource).map { link, locators in
                    (href: link.href, fractions: locators.compactMap { $0.locations.totalProgression })
                })
            }
            let stored = spans
            await Task.detached(priority: .utility) {
                ReaderPageMapCache.store(map, key: key)
                if let stored { ResourceSpansCache.store(stored, key: key) }
            }.value
            return EPUBIndex(map: map, spans: spans)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    private static func open(_ url: URL) async -> Publication? {
        guard let fileURL = FileURL(url: url) else { return nil }
        let retriever = AssetRetriever(
            formatSniffer: DefaultFormatSniffer(), resourceFactory: FileResourceFactory(),
            archiveOpener: DefaultArchiveOpener())
        guard case .success(let asset) = await retriever.retrieve(url: fileURL) else { return nil }
        let opener = PublicationOpener(parser: DefaultPublicationParser())
        guard case .success(let publication) = await opener.open(asset: asset, allowUserInteraction: false)
        else { return nil }
        return publication
    }

    // MARK: PDF

    /// The PDF's page count (0 when it can't be read), read off the main thread.
    static func pdfPageCount(fileURL: URL) async -> Int {
        await Task.detached(priority: .utility) { PDFDocument(url: fileURL)?.pageCount ?? 0 }.value
    }
}

/// Per-book disk cache of `ReaderResourceSpans`, next to the page maps.
enum ResourceSpansCache {
    private static func url(for key: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let safe = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined().prefix(120)
        return dir.appendingPathComponent("PageMaps", isDirectory: true)
            .appendingPathComponent("\(safe)-spans-v1.json")
    }

    static func load(key: String) -> ReaderResourceSpans? {
        guard let url = url(for: key), let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count < 2_000_000 else { return nil }
        return try? JSONDecoder().decode(ReaderResourceSpans.self, from: data)
    }

    static func store(_ spans: ReaderResourceSpans, key: String) {
        guard let url = url(for: key), let data = try? JSONEncoder().encode(spans) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    #if DEBUG
    static func remove(key: String) {
        if let url = url(for: key) { try? FileManager.default.removeItem(at: url) }
    }
    #endif
}
#endif
