// Purpose: Task 0185. Starts the EPUB reader's WebContent processes while the
// library is on screen, so opening a book doesn't wait for them (see
// `EPUBWebViewPool` in vendored Readium).
//
// @coordinates-with: LibraryView.swift, Readium EPUBWebViewPool.swift

import ReadiumNavigator

@MainActor
enum ReaderWebViewPrewarm {
    /// On launch: past the library's first frame (the first web view sets
    /// WebKit up on the main thread).
    static let launchDelay: Duration = .milliseconds(100)
    /// On return from the reader: past the pop animation (~0.35 s) and the
    /// closed navigator's web-view teardown.
    static let readerClosedDelay: Duration = .milliseconds(500)

    /// Tops up the pool when the library holds an EPUB. A library with only
    /// PDFs never needs a web view, so it keeps no idle processes.
    static func libraryShown<Formats: Sequence<String>>(formats: Formats) {
        guard formats.contains(where: { $0.lowercased() == "epub" }) else { return }
        EPUBWebViewPool.prewarm()
    }
}
