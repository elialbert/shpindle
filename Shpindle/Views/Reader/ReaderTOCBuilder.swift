// Purpose: Builds table of contents entries for a given book format.
// Extracted from ReaderContainerView to reduce file size (pure refactor).
// Static methods - no instance state.
//
// @coordinates-with ReaderContainerView.swift, TOCBuilder.swift, EPUBParser.swift

import Foundation
import PDFKit
import os

/// Builds TOC entries for each supported book format.
/// All methods are static and run asynchronously.
enum ReaderTOCFactory {

    private static let logger = TailLogger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.elialbert.shpindle",
        category: "TOC"
    )

    /// Bug #313 r2: a TOC build plus the book's full spine href order (EPUB
    /// only) — the spine order lets `TOCSheet` fall back to the nearest
    /// PRECEDING entry when the current spine item has no TOC entry (the
    /// book's own toc page; chapter prose bodies when the nav titles the
    /// chapter cover pages).
    struct DetailedResult: Sendable {
        let entries: [TOCEntry]
        let spineHrefs: [String]
    }

    /// Builds table of contents entries for the given book format.
    static func buildTOC(
        format: String,
        fileURL: URL,
        fingerprint: DocumentFingerprint
    ) async -> [TOCEntry] {
        await buildTOCDetailed(
            format: format, fileURL: fileURL, fingerprint: fingerprint
        ).entries
    }

    /// Bug #313 r2: like `buildTOC`, but also returns the EPUB spine href
    /// order (empty for every other format).
    static func buildTOCDetailed(
        format: String,
        fileURL: URL,
        fingerprint: DocumentFingerprint
    ) async -> DetailedResult {
        switch format {
        case "epub":
            return await epubCache.result(for: fingerprint) {
                await buildEPUBTOC(fileURL: fileURL, fingerprint: fingerprint)
            }

        case "pdf":
            let entries = await Task.detached {
                extractPDFOutline(from: fileURL, fingerprint: fingerprint)
            }.value
            return DetailedResult(entries: entries, spineHrefs: [])

        default:
            return DetailedResult(entries: [], spineHrefs: [])
        }
    }

    private static let epubCache = EPUBTOCCache()

    /// Task 0205: a memory warning drops the finished tables of contents
    /// (they rebuild on the next open); builds in flight finish as usual.
    static func dropCachedContents() {
        Task { await epubCache.removeCompleted() }
    }

    #if DEBUG
    static func cachedContentsCount() async -> Int { await epubCache.completedCount }
    #endif

    private actor EPUBTOCCache {
        private var inFlight: [DocumentFingerprint: Task<EPUBResult, Never>] = [:]
        private var completed: [DocumentFingerprint: DetailedResult] = [:]
        private var insertionOrder: [DocumentFingerprint] = []

        var completedCount: Int { completed.count }

        func removeCompleted() {
            completed.removeAll()
            insertionOrder.removeAll()
        }

        func result(
            for fingerprint: DocumentFingerprint,
            build: @escaping @Sendable () async -> EPUBResult
        ) async -> DetailedResult {
            if let cached = completed[fingerprint] { return cached }
            if let task = inFlight[fingerprint] { return await task.value.toc }

            let task = Task.detached(priority: .utility, operation: build)
            inFlight[fingerprint] = task
            let result = await task.value
            inFlight[fingerprint] = nil
            if result.cacheFallback {
                // Bound the number of books retained during an app session.
                if insertionOrder.count == 16 {
                    completed.removeValue(forKey: insertionOrder.removeFirst())
                }
                insertionOrder.append(fingerprint)
                completed[fingerprint] = result.toc
            }
            return result.toc
        }
    }

    private struct EPUBResult: Sendable {
        let toc: DetailedResult
        let cacheFallback: Bool
    }

    private static func buildEPUBTOC(
        fileURL: URL, fingerprint: DocumentFingerprint
    ) async -> EPUBResult {
        let parser = EPUBParser()
        do {
            let metadata = try await parser.open(url: fileURL, prefetchReadingResources: false)
            let spine = metadata.spineItems
            let needsFallback = await !parser.hasAuthoredTOC
            var entries: [TOCEntry] = []
            if needsFallback {
                let chapters = await EPUBTOCFallback.chapters(in: spine, parser: parser)
                entries = TOCBuilder.fromEPUBChapters(chapters, fingerprint: fingerprint)
            }
            if entries.isEmpty {
                entries = TOCBuilder.fromSpineItems(spine, fingerprint: fingerprint)
            }
            await parser.close()
            return EPUBResult(
                toc: DetailedResult(entries: entries, spineHrefs: spine.map(\.href)),
                cacheFallback: needsFallback
            )
        } catch {
            await parser.close()
            return EPUBResult(toc: DetailedResult(entries: [], spineHrefs: []), cacheFallback: false)
        }
    }

    /// Extracts outline entries from a PDF document.
    /// Nonisolated so it can run off-main-actor in Task.detached.
    nonisolated private static func extractPDFOutline(
        from url: URL,
        fingerprint: DocumentFingerprint
    ) -> [TOCEntry] {
        guard let document = PDFDocument(url: url),
              let outline = document.outlineRoot else { return [] }
        var entries: [(title: String, level: Int, page: Int)] = []
        walkOutline(outline, document: document, level: 0, into: &entries)
        return TOCBuilder.fromPDFOutline(entries: entries, fingerprint: fingerprint)
    }

    nonisolated private static func walkOutline(
        _ node: PDFOutline,
        document: PDFDocument,
        level: Int,
        into entries: inout [(title: String, level: Int, page: Int)]
    ) {
        for i in 0..<node.numberOfChildren {
            guard let child = node.child(at: i) else { continue }
            if let label = child.label,
               let dest = child.destination,
               let page = dest.page {
                let pageIndex = document.index(for: page)
                entries.append((title: label, level: level, page: pageIndex))
            }
            walkOutline(child, document: document, level: level + 1, into: &entries)
        }
    }
}
