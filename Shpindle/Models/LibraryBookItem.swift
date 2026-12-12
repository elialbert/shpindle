import Foundation

/// Lightweight value type for book metadata for library display.
struct LibraryBookItem: Sendable, Identifiable, Equatable, Hashable {
    var id: String { fingerprintKey }

    let fingerprintKey: String
    let title: String
    let author: String?
    let coverImagePath: String?
    let format: String
    let fileByteCount: Int64
    let addedAt: Date
    let lastOpenedAt: Date?
    let isFavorite: Bool
    var lastReadAt: Date?
    /// File-presence state. Anything but `.local` shows as missing its file.
    let fileState: BookFileState
    let tags: [String]

    /// Fractional reading progress in `[0, 1]`, or `nil` when the book
    /// has never been opened / no reading position is recorded yet.
    /// Projected from `ReadingPosition.locator.totalProgression`
    /// (feature #60 WI-8). Drives the grid-card progress strip /
    /// finished checkmark and the list-row progress ring.
    let progressFraction: Double?

    /// Indexing-produced total page count (`Book.totalPageCount`). `nil`
    /// for books not yet indexed, or reflowable formats without a fixed
    /// pagination. Drives the Book Details sheet's Pages row (feature #61).
    let totalPageCount: Int?

    /// The device holds a verified copy of a Shpindex book, so "Remove download" can drop the file
    /// and the server can serve it again (task 0125). False for local-only books.
    let canRemoveDownload: Bool

    init(
        fingerprintKey: String,
        title: String,
        author: String?,
        coverImagePath: String?,
        format: String,
        fileByteCount: Int64,
        addedAt: Date,
        lastOpenedAt: Date?,
        isFavorite: Bool,
        lastReadAt: Date? = nil,
        fileState: BookFileState = .local,
        tags: [String] = [],
        progressFraction: Double? = nil,
        totalPageCount: Int? = nil,
        canRemoveDownload: Bool = false
    ) {
        self.fingerprintKey = fingerprintKey
        self.title = title
        self.author = author
        self.coverImagePath = coverImagePath
        self.format = format
        self.fileByteCount = fileByteCount
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.isFavorite = isFavorite
        self.lastReadAt = lastReadAt
        self.fileState = fileState
        self.tags = tags
        self.progressFraction = progressFraction
        self.totalPageCount = totalPageCount
        self.canRemoveDownload = canRemoveDownload
    }

    // MARK: - Reading-progress state (feature #60 WI-8)

    /// Three-way reading-progress state the Library card + row render,
    /// mirroring the design's `progress === 0 / 0 < p < 1 / p === 1`
    /// branches in `shpindle-library.jsx`. Centralised here so the grid
    /// card and the list row agree on the boundary rules and the
    /// classification is unit-testable without a SwiftUI render.
    enum ReadingProgressState: Sendable, Equatable {
        /// Never opened, or no position recorded. The card shows no
        /// progress strip; the row shows the format chip alone.
        case notStarted
        /// Partially read — associated value is the progress fraction,
        /// strictly between 0 and 1.
        case inProgress(Double)
        /// Fully read (`progressFraction >= 1`). The card shows the
        /// finished checkmark; the row shows the "Finished" label.
        case finished
    }

    /// Classifies `progressFraction` into `ReadingProgressState`.
    /// `nil`, non-finite (NaN / ∞), zero, or negative fractions are
    /// `.notStarted`; `>= 1.0` is `.finished` (tolerating rounding
    /// drift past 1); anything strictly between is `.inProgress`. The
    /// view layer reads this rather than re-deriving the boundaries.
    var readingProgressState: ReadingProgressState {
        guard let fraction = progressFraction,
              fraction.isFinite, fraction > 0 else { return .notStarted }
        if fraction >= 1.0 { return .finished }
        return .inProgress(fraction)
    }

    // MARK: - File-state helpers (feature #47 WI-5)

    /// True when the row's bytes are local and the reader can open
    /// directly. Drives the Share menu visibility, the row tap target,
    /// and the reader-open gate.
    var isReadable: Bool { fileState == .local }


    /// True when the Share menu should be visible. Omitted for any
    /// non-`.local` row — there are no bytes to share.
    var canShare: Bool { isReadable }

    // MARK: - Computed Display Properties

    /// Uppercased format badge label (e.g. "EPUB", "PDF", "TXT").
    var formatBadge: String {
        ReadingTimeFormatter.formatBadgeLabel(format: format)
    }

    /// Sandbox file URL for the imported book.
    /// Uses the same convention as BookImporter: fingerprintKey with colons replaced
    /// by underscores, stored under Application Support/ImportedBooks/.
    var resolvedFileURL: URL {
        ImportedBookFileURL.resolve(fingerprintKey: fingerprintKey, format: format)
    }

    /// SF Symbol name for the book's format.
    var formatIcon: String {
        switch format.lowercased() {
        case "epub": return "book.fill"
        case "pdf": return "doc.fill"
        case "txt": return "doc.text.fill"
        case "md": return "doc.richtext.fill"
        case "azw3": return "book.fill"
        default: return "doc.fill"
        }
    }
}
