// Purpose: Internal rendering-engine selector for the reader. Replaces the
// user-visible ReadingMode (Native/Unified) toggle with a per-format engine
// chosen entirely inside the app (feature #54).
//
// Key decisions:
// - One engine per rendering host, plus the unsupported-Kindle notice. EPUB renders only through Readium
//   (task 0012 removed the legacy WKWebView EPUB engine).
// - `resolve(format:)` is a pure, total function over BookFormat.
// - String-backed RawRepresentable so the value is stable and debuggable;
//   it is NOT persisted (no UserDefaults key) — the engine is derived from
//   the book's format on every open.
//
// @coordinates-with: BookFormat.swift — `resolve(format:)` input
// @coordinates-with: ReaderContainerView.swift — dispatch consumer (WI-3)

/// The rendering engine used for a book, selected internally by format.
///
/// This is an implementation detail: unlike the retired `ReadingMode`, it is
/// never shown to the user and never persisted. The reader dispatcher calls
/// `resolve(format:)` to pick the host for a book.
enum ReaderEngine: String, Sendable, Hashable, CaseIterable {
    /// Native TXT reader (UITextView / chunked UITableView host).
    case textNative
    /// Native Markdown reader (UITextView with attributed string).
    case markdownNative
    /// Readium Swift Toolkit EPUB reader (`EPUBNavigatorViewController`).
    case epubReadium
    /// No on-device reader: Kindle entries show the "needs Shpindex" notice (task 0033).
    case unsupportedKindle
    /// PDF reader (PDFKit `PDFView`).
    case pdfKit

    /// Selects the rendering engine for a book format.
    ///
    /// Total over `BookFormat` — every case maps to exactly one engine.
    static func resolve(format: BookFormat) -> ReaderEngine {
        switch format {
        case .txt:  return .textNative
        case .md:   return .markdownNative
        case .epub: return .epubReadium
        case .azw3: return .unsupportedKindle
        case .pdf:  return .pdfKit
        }
    }
}
