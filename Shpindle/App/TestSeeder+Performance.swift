#if DEBUG
import Foundation
import UIKit

extension TestSeeder {
    static func seedPerformanceFixture(path: String, persistence: PersistenceActor) async {
        do {
            let source = URL(fileURLWithPath: path)
            let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard bytes > 0, bytes <= 32 * 1024 * 1024 else { return }
            let fingerprint = DocumentFingerprint(
                contentSHA256: String(repeating: "6", count: 64),
                fileByteCount: Int64(bytes), format: .epub
            )
            let key = fingerprint.canonicalKey
            let destination = ImportedBookFileURL.resolve(fingerprintKey: key, format: "epub")
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            _ = try await persistence.insertBook(BookRecord(
                fingerprintKey: key, title: "Large Performance Fixture", author: "Shpindle Tests",
                coverImagePath: nil, fingerprint: fingerprint,
                provenance: ImportProvenance(source: .localCopy, importedAt: Date(), originalURLBookmarkData: nil),
                addedAt: Date()
            ))
            try await seedPerformanceBookmark(persistence: persistence, fingerprint: fingerprint, href: "chapter-1.xhtml")
            if ProcessInfo.processInfo.arguments.contains("--perf-seed-saved-position") {
                try await seedReadiumPosition(
                    persistence: persistence, fingerprint: fingerprint, href: "chapter-1.xhtml", progression: 0.30
                )
            }
        } catch {
            AppLogger.general.warning("Could not seed the performance fixture: \(error, privacy: .private)")
        }
    }

    /// Task 0114: a generated text PDF ("Performance PDF Fixture") so the
    /// perf run can drag the PDF scrubber. Seeded with `--perf-seed-pdf`.
    static let performancePDFArgument = "--perf-seed-pdf"

    static func seedPerformancePDF(persistence: PersistenceActor, pages: Int = 120) async {
        do {
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
                let paragraph = String(repeating: "The keeper climbed the harbor stairs at dusk. ", count: 40)
                for page in 1...pages {
                    context.beginPage()
                    ("Page \(page)\n\n" + paragraph as NSString)
                        .draw(in: bounds.insetBy(dx: 54, dy: 54), withAttributes: attributes)
                }
            }
            let fingerprint = DocumentFingerprint(
                contentSHA256: String(repeating: "7", count: 64),
                fileByteCount: Int64(data.count), format: .pdf
            )
            let key = fingerprint.canonicalKey
            let destination = ImportedBookFileURL.resolve(fingerprintKey: key, format: "pdf")
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            _ = try await persistence.insertBook(BookRecord(
                fingerprintKey: key, title: "Performance PDF Fixture", author: "Shpindle Tests",
                coverImagePath: nil, fingerprint: fingerprint,
                provenance: ImportProvenance(source: .localCopy, importedAt: Date(), originalURLBookmarkData: nil),
                addedAt: Date()
            ))
        } catch {
            AppLogger.general.warning("Could not seed the performance PDF: \(error, privacy: .private)")
        }
    }

    static func seedPerformanceBookmark(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint, href: String
    ) async throws {
        let locator = Locator(
            bookFingerprint: fingerprint, href: href, progression: 0.30,
            totalProgression: nil, cfi: nil, page: nil, charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil, textQuote: nil,
            textContextBefore: nil, textContextAfter: nil
        )
        _ = try await persistence.addBookmark(
            locator: locator, title: "Performance bookmark", toBookWithKey: fingerprint.canonicalKey
        )
    }
}
#endif
